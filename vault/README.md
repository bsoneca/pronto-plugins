# vault

An app's sensitive columns are stored as ciphertext that only a private key can open. The code that writes them holds public keys alone, so a leaked writer or a database dump yields nothing readable, and a value copied to another row, column or owner refuses to open.

The design, its alternatives and its open questions are in [DESIGN.md](DESIGN.md).

## What it protects against

- A database dump or backup: values are ciphertext.
- A leaked or compromised writer: it holds public keys, so it can add values but cannot read any.
- A row moved to another owner, column, table or app: the context is bound into the encryption, so the value opens only where it was written.
- Tampering: one changed byte makes the value refuse to open.

## What it does not protect against

- A process that holds a private key (a reader) sees plaintext. Keep readers few and named in the spec.
- Readers must hold the private key today. A separate decrypt service that holds the keys and answers readers is a later phase.
- Integrity covers modification, not substitution. Anyone with write access to the database and the public keys can replace a value with a freshly sealed one for the same context, and it will open. Sender authentication (HPKE auth mode, or a signature by the writer) is a later phase.
- It does not hide that a row exists, its size, or who has a key (kids are visible in the value).

## How it works

Each value gets a fresh random 256-bit key (the DEK). The plaintext is encrypted with AES-256-GCM under the DEK, with the context as associated data. The DEK is wrapped to each recipient's public key with HPKE (RFC 9180, base mode), by default over X-Wing, a post-quantum hybrid KEM (pv2, below); pv1, the older format, wraps over DHKEM(X25519, HKDF-SHA256) and is open-only (below). Both use HKDF-SHA256 and AES-256-GCM. Each wrap's `info` is `<format>|<its kid>` (`pv2|...`, or `pv1|...`) and its associated data is the context plus the whole ordered kid list, so an entry that is stripped, reordered or relabelled no longer opens. HPKE and the AEAD come from [hpke-js](https://github.com/dajiaji/hpke-js) (`@hpke/core` 1.10.1, `@hpke/dhkem-x25519` 1.8.1, `@hpke/hybridkem-x-wing` 0.7.1 with `mlkem` 2.7.2, and the `@hpke/common` 1.13.0 they resolve to, all pinned exactly, hashes in `deno.lock`) and WebCrypto; nothing is hand-rolled.

The context is the canonical text `pv1|app|table|column|row|owner`, in every format: `pv1` there is a tag bound into every stored value, not a version, and never changes (changing it would make every stored value unopenable). Every field must be non-empty, well-formed Unicode and free of `|`; otherwise sealing is refused, so no two contexts share their bytes.

## Format

Keys are typed strings: `pk2.<base64url>` for a pv2 public key and `sk2.<base64url>` for its private one (`pk1.` and `sk1.` for pv1). `seal` takes only public keys and `open` and `rewrap` only private ones, so one half is never mistaken for the other. A sealed value is a string of base64url (no padding) fields joined by `.`:

```
pv2.<n>.<kid>.<enc>.<wrapped>[.<kid>.<enc>.<wrapped>...].<iv>.<ct>
```

`n` is the recipient count; each recipient has its kid, its HPKE encapsulated key and its wrapped DEK; `iv` is the 96-bit GCM nonce and `ct` the ciphertext with its tag. A kid is `[a-z0-9_-]+@<int>`: a name and a version.

## API (`vault.ts`)

- `generateKeyPair(kid, format = "pv2")` returns `{kid, publicKey, privateKey}`: a `pk2.`/`sk2.` pair by default. For tools; an app never calls it at run time.
- `seal({recipients: [{kid, publicKey}], context, plaintext, legacy?})` returns the string. Needs public keys only. A `pk1.` recipient is refused with `VaultError("pv1 is open-only")` unless the call passes `legacy: "pv1"`.
- `open({key: {kid, privateKey}, context, sealed})` returns bytes. Any failure (wrong key, kid absent, wrong context, tampering, malformed input) is the same `VaultError("cannot open")`.
- `rewrap({key, context, sealed, recipients, legacy?})` returns a new string with the same DEK, iv and ciphertext, wrapped to the new recipients. pv1 to pv2 needs no option; to pv1 it needs `legacy: "pv1"`; pv2 to pv1 is refused even with it.
- `kidsOf(sealed)` lists the kids without decrypting.

A plaintext is at most `MAX_PLAINTEXT` (1 MiB), and `open` refuses longer input before parsing it. `rewrap` checks the new recipients before it opens anything. The DEK is never returned or logged, and is zeroed after use. The module imports `@hpke/core`, `@hpke/dhkem-x25519`, `@hpke/hybridkem-x-wing` and `mlkem` (and `@hpke/common`, which they resolve to) as `npm:` specifiers (Deno); Node users pin all five packages in their own lockfile at the versions in `deno.lock`, map the imports to them, and run the rest unchanged, since it uses only WebCrypto and `Uint8Array`.

## Rotation

To add or remove a key, `rewrap` every value with a key that can still open it and the new recipient set. The data is not re-encrypted, so rotation is cheap and a writer needs nothing. A removed key stops opening the rewrapped value; copies of the old value it could open stay readable to it, so a compromised key also needs the data re-sealed with a new DEK.

## Design in CUE (`vault.cue`)

An app writes `vault: #Vault & {...}`: `keys` (kid to public key) and `sealed` (a name to `#Sealed`: table, column, the column that names the owner, recipient kids, writers, readers). A recipient that is not in `keys` is an error.

- `minFormat` is `"pv2"` by default: a sealed field with a `pk1.` recipient is an error unless the app says `minFormat: "pv1"`, the explicit legacy escape. A `pk1.` key may still be listed in `keys` and in a field's `opens`.
- `next` (optional, per field) lists the recipients the app switches to behind its own flag: kids in `keys`, all of the newest format (pk2 today), never also a recipient. Nothing is sealed to them until they move into `recipients`. Store each reader's private key before its kid goes into `next`: `vault/keys.ts` resolves `next` too, so a reader whose store lacks it fails to start.
- `opens` (optional, per field) lists kids readers still hold to open older values (a pv1 key after the move to pv2): in `keys`, never also a recipient, never sealed to. `vault/keys.ts` resolves a reader's recipients, `next` and `opens`; `vault/emit.ts` emits `minFormat`, `next` and `opens` with the rest of the public spec.
- The old `experimental: pv2` switch is gone: the definition is closed, so writing it is an error.

One field's recipients share a format, and `next` is checked the same way, so a later format reuses all of this. No definition has a field for a private key. The emitter holds the spec to `#Vault` even if the app forgot to, and refuses any value that is a private key (`sk1.`, `sk2.`). `deno run -A vault/emit.ts <cue dir> <out.js>` writes the public part to JS for the app's `generate`.

Cases are in `tests/unit/vault.cue`, on test-only keys in `tests/unit/vault.js`.

## pv2: post-quantum hybrid, the default

`pv2` wraps the DEK with HPKE over X-Wing, the X25519 + ML-KEM-768 hybrid KEM, with HKDF-SHA256 and AES-256-GCM. It is the `MLKEM768-X25519` suite of draft-ietf-hpke-pq (codepoint 0x647a). Its keys are `pk2.` (1216 bytes) and `sk2.` (32 bytes, a seed); a value is `pv2.<n>.<kid>.<enc>.<wrapped>[...].<iv>.<ct>` with a 1120-byte `enc`, so a value grows by about 1.6 KB per recipient. One value's recipients share a format; `seal` refuses a mix.

pv1 is open-only: every value already sealed as pv1 opens, and `rewrap` moves it to pv2 (the data, iv and ciphertext are unchanged), but nothing new is sealed to a `pk1.` key unless the caller passes `legacy: "pv1"` (and the spec says `minFormat: "pv1"`). pv2 never goes back to pv1.

Standing. X-Wing is a draft, not an RFC: draft-ietf-hpke-pq (codepoint 0x647a) and draft-connolly-cfrg-xwing-kem, and `@hpke/hybridkem-x-wing` 0.7.1 is a 0.x library, pinned exactly with hashes in `deno.lock`. The code is guarded by known-answer cases: the 0x647a vector of draft-ietf-hpke-pq (`tests/unit/vault_xwing_kat.cue`: the KEM, the whole key schedule and the suite pv2 ships) and the three vectors of draft-connolly-cfrg-xwing-kem (seed to public key, encapsulation with the vector's eseed, decapsulation), so a library bump that changes a byte fails a case.

Why a hybrid is safe. The combiner hashes both shared secrets together with the X25519 ciphertext and public key, so a value stays confidential if either X25519 or ML-KEM-768 holds: a quantum computer that breaks X25519 learns nothing while ML-KEM-768 stands, and a flaw found in ML-KEM-768 leaves X25519 as it was. pv2 is therefore never weaker than pv1 (X25519 alone), and unlike pv1 it resists a dump taken today and opened by a quantum computer later.

Migration. When the final RFC lands, add `pv3` the same way: `minFormat` and the newest-format prefix in `vault.cue` move up one, and an app moves with expand and contract. List the pv3 keys in `next` and the pv2 keys in `opens`; `rewrap` every value pv2 to pv3 (DEK, iv and ciphertext unchanged); then move `next` into `recipients`, behind the app's own flag. pv2 becomes open-only, as pv1 is now.
