# RFC - Vault: public-key encryption for app columns

| Status | Author | Reviewers | Decision owner | Date |
| --- | --- | --- | --- | --- |
| Library decided (merged); key custody open | Bruno Fonseca | Opus code and security review | Bruno Fonseca | 2026-12-10 |

PRONTO-3505 · [bsoneca/pronto-plugins#908](https://github.com/bsoneca/pronto-plugins/pull/908) · [README.md](README.md)

## Summary

Pronto apps store sensitive columns as ciphertext that only a named reader's private key opens, using the `vault/` library merged in pronto-plugins on 2026-12-10. Coach adopted it first. The vault itself is decided; what is still open is who holds each app's private keys.

## Context

A pronto app keeps its data in Postgres. Every service with database access reads it in plaintext, and so does every dump and backup. Coach stores data that only a few services should read, and other apps will follow. Before #908 the framework had no column encryption, so each app would have built its own.

The vault ships as a library in pronto-plugins (`vault/vault.ts`, `vault/vault.cue`, `vault/emit.ts`). Coach copies it in and seals its Garmin tokens behind its own flag, `coach_vault`.

Terms: a *hatch* is the app code that may perform effects; a *Jessie handler* is a pure transform that may not. *CDC* (change data capture) carries committed rows to pipelines and live queries. *Expand and contract* adds the new thing, migrates, then removes the old, so old and new releases run side by side.

## Goals and non-goals

Goals:

- A database dump, a backup or a writer's stolen keys open no stored value.
- Writers need only public keys.
- A value copied to another row, column, owner, table or app does not open.
- Routine key rotation doesn't re-encrypt the data; only a compromised key does.
- Each app declares its sealed fields, recipients, writers and readers once, in CUE.

Non-goals:

- Hiding plaintext from a reader: it holds the private key.
- Stopping someone with database write access from replacing a value with a freshly sealed one (no sender authentication).
- A decrypt service in front of readers.
- Hiding that a row exists, its size, or which keys can open it.

## Design

Each value is encrypted under its own random key, and that key is wrapped to every reader's public key with HPKE (Hybrid Public Key Encryption, RFC 9180). Writers seal with public keys, and only a reader's private key opens. Every value is bound to the place it was written. `rewrap` rotates keys without touching the ciphertext.

```mermaid
flowchart LR
  W[Writer hatch<br/>pk2. keys only] -- seal --> DB[(Postgres<br/>pv2 string)]
  DB -- open --> R[Reader hatch<br/>sk2. key]
  DB -- rewrap --> DB
  CUE[vault.cue<br/>fields, recipients] -- emit.ts --> W
```

### Encrypt each value under its own key, wrapped with HPKE

Each value gets a fresh 256-bit data key (DEK) and a random 96-bit IV, and is encrypted with AES-256-GCM. The DEK is wrapped to each recipient with HPKE base mode, by default over X-Wing (below), with HKDF-SHA256 and AES-256-GCM (pv1: DHKEM(X25519, HKDF-SHA256), open-only). The vault implements no primitive: HPKE comes from hpke-js and AES-GCM from WebCrypto. The hpke-js packages are pinned exactly, with hashes in `vault/deno.lock`, and ci checks the code against that lock, frozen. The vault zeroes the DEK after use, and every failure to open raises the same `VaultError("cannot open")`.

### Bind each value to its app, table, column, row and owner

The context `pv1|app|table|column|row|owner` is the associated data of the encryption and of every wrap, so a value moved anywhere else does not open. Each wrap is also bound to the ordered list of key ids, so a stripped, reordered or relabelled entry does not open either. `seal` refuses a context field that is empty, contains `|` or is malformed Unicode.

### Store one text string per value, with typed keys

A sealed value is `pv2.<n>.<kid>.<enc>.<wrapped>[…].<iv>.<ct>` (`pv1.` for an older one), with enc, wrapped, iv and ct in base64url, and 1 to 64 recipients and at most 1 MiB of plaintext. The parser accepts only the canonical spelling and checks sizes before any decryption. Public keys are `pk2.…` (pv2; `pk1.…` for open-only pv1) and private keys `sk2.…` (`sk1.…`). `seal` accepts only public keys and `open` only a private key; `rewrap` takes a private key to open and public keys for the new recipients. A key id (kid) is a name and a version, such as `coach-key@1`. The API is five functions: `generateKeyPair`, `seal`, `open`, `rewrap` and `kidsOf` ([README](README.md)).

### Wrap with a post-quantum hybrid by default, keep pv1 open-only

A value's DEK is wrapped with HPKE over X-Wing (X25519 + ML-KEM-768, the `MLKEM768-X25519` suite of draft-ietf-hpke-pq, codepoint 0x647a), format pv2, the default. Why safe: X-Wing's combiner hashes both shared secrets together with the X25519 ciphertext and public key, so the wrapped key stays confidential if either X25519 or ML-KEM-768 holds, and pv2 is never weaker than pv1. Standing: a draft, not an RFC; `@hpke/hybridkem-x-wing` 0.7.1 is 0.x, pinned exactly with hashes in `deno.lock`, and known-answer cases (draft-ietf-hpke-pq and draft-connolly-cfrg-xwing-kem vectors) fail a library change that alters a byte. pv1 stays readable: `open` opens it, `rewrap` moves it to pv2 without re-encrypting the data, and `seal` and `rewrap` refuse a `pk1.` recipient (`"pv1 is open-only"`) unless the call passes `legacy: "pv1"`; the spec says the same with `minFormat` (pv2 by default), `next` and `opens`. The data's context tag `pv1|...` is unchanged: it is a tag bound into every stored value, not a version.

When the RFC lands, add pv3 the same way: the newest-format prefix and `minFormat` in `vault.cue` move up, an app lists the pv3 keys in `next` and the pv2 keys in `opens`, `rewrap`s every value pv2 to pv3 (DEK, iv and ciphertext unchanged), then moves `next` into `recipients` behind its flag; pv2 becomes open-only.

### Rotate keys by expand, rewrap, contract

A release is not atomic, so old and new writers run side by side, and rotation follows Pronto's expand-and-contract rule:

1. Expand: add the new key to the spec and release, so every writer seals to both old and new keys.
2. Rewrap: `rewrap` every stored value to the new set. The IV and ciphertext stay the same, and writers need nothing.
3. Contract: remove the old key once the release that added the new key is the oldest one still running.

A kid is minted once and never reused; a new key gets a new version. A removed key can't open rewrapped values, but it still opens any old copy it saw. A compromised key therefore needs its data re-sealed under a new DEK.

### Declare sealed fields in CUE and emit public keys only

An app writes `vault: #Vault & {...}` ([vault.cue](vault.cue)). It lists the app's keys and, for each sealed field, its table, column, owner column, recipients, writers and readers. No definition has a field for a private key, and a recipient missing from `keys` is an error. The app's `generate` runs `vault/emit.ts`, which vets the spec against `#Vault` and refuses any private-key (`sk1.`, `sk2.`) value before it writes JS.

### Seal and open run as recorded effects, never inside a pure transform

`seal` draws a random DEK and IV, and the module uses async WebCrypto and a class. Neither fits a Jessie handler, which must be pure and replayable. Adopting apps therefore call the vault from a hatch, as an effect whose result is recorded. The sealed string stored in the row is that record: a replay reads it and never seals again. A reader receives its private key (`sk2.`) as a capability granted to its hatch, not as ambient configuration.

### Sealed columns are opaque to queries and pipelines

Every value has a fresh DEK and IV, so equal plaintexts give different strings. Live queries, pipelines and CDC move a sealed column as bytes; they can't filter, join, sort or index on it. A reader never writes opened plaintext into a table or view that a pipeline moves, or the plaintext would flow into every derived view and the CDC ledger. A field that must be queried stays out of the vault.

### Readers get their key from a configurable source (proposed, PRONTO-3597)

Each app names where its private keys live, as a [vals](https://github.com/helmfile/vals) reference in `vault.cue`, and works the same on any host. Writers and the sealed format don't change.

| App | `keySource` | Store |
| --- | --- | --- |
| Coach | `ref+vault://…` | OpenBao key-value store |
| An app on Google Cloud | `ref+gcpsecrets://PROJECT/SECRET` | Google Secret Manager |
| Default | `ref+sops://file#/key` | SOPS + age in git, as today |

Each release target resolves the reference at deploy time into what it delivers: a Kubernetes Secret, an environment variable or a file. The reader's hatch reads its `sk` key from there, so no app calls a secrets service at run time. vals is Apache-2.0 and a single CLI, so nothing ties an app to Kubernetes or to one cloud. External Secrets Operator was rejected because it runs only on Kubernetes.

## Cross-cutting concerns

| Concern | Impact |
| --- | --- |
| Security | Protects dumps, backups and leaked writers. Does not protect against readers, or against a database writer substituting a freshly sealed value. One Opus code and security review: no P1; 3 P2s and 6 P3s fixed before merge. Quantum: AES-256 and SHA-256 hold; the wrap is pv2 by default, X-Wing (X25519 + ML-KEM-768), so a dump taken today stays closed to a large quantum computer while ML-KEM-768 holds, and to a flaw in it while X25519 holds. pv1 (X25519 alone) is open-only (PRONTO-3598, PRONTO-3869). X-Wing is a draft, not an RFC, in a 0.x library: guarded by known-answer cases, with the move to a final format already designed (below). |
| Privacy / LGPD | Adopting apps seal personal data, but key ids and value sizes stay visible. |
| Observability | No change: the library writes no logs or metrics, so no DEK or plaintext can leak through them. |
| Cost | No service to run and no network call. Per value, one HPKE operation per recipient to seal and one to open. Each recipient adds about 120 bytes, and base64url adds a third to the ciphertext. |

## Rollout

1. Merge `vault/` in pronto-plugins with 29 unit cases (`tests/unit/vault.cue`) run by ci. Done 2026-12-10, with no flag: no app called it, so production was unchanged.
2. Coach adopts it behind its own pronto-flags flag, `coach_vault`: keys from `generateKeyPair`, the private key `coach-service@1` in SOPS (age), the public key in coach's spec. Done 2026-12-11 (bsoneca/pronto#2481, #2483); the flag is off where released.
3. Each further app adopts it the same way, behind its own flag.

Undo: before any app adopts it, removing `vault/` changes nothing. After adoption, undo is the app's flag. Each app's adoption decides what flag-off does with new values: refuse them, or store them as before. Values already sealed still need a reader key, so the key must outlive the flag.

## Alternatives

| Option | Why not |
| --- | --- |
| Postgres or disk encryption at rest | Every service and every dump sees plaintext. |
| One symmetric app key (pgcrypto, AES in the app) | Every writer holds the key that reads everything. |
| Cloud KMS envelope encryption | An RPC on every read and write, which Pronto avoids between parts of an app; apps also run on the Contabo node and locally. |
| age or libsodium sealed boxes | No standard associated data, so binding to row and owner would be hand-built. |
| Our own X25519, HKDF and AES-GCM construction | Hand-rolled crypto; HPKE is the RFC for exactly this. |

## Open questions

| Question | Owner | Due |
| --- | --- | --- |
| Who holds each app's private keys beyond SOPS, and which services on the node may use them to decrypt? Coach first (PRONTO-3599). | Bruno Fonseca | TODO(author) |
| Should the lattice tie `writers` and `readers` to deployment, so only a listed reader's service is given a private key? Today nothing enforces the lists. | Bruno Fonseca | TODO(author) |
| Should rotation run as a statechart (expand, rewrap, contract) with its rewrap writes recorded, instead of a one-off tool? | Bruno Fonseca | TODO(author) |
| Add a decrypt service, so readers never hold keys? | Bruno Fonseca | TODO(author) |
| Add sender authentication (HPKE auth mode or a writer's signature) against substitution? | Bruno Fonseca | TODO(author) |
