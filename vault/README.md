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

Each value gets a fresh random 256-bit key (the DEK). The plaintext is encrypted with AES-256-GCM under the DEK, with the context as associated data. The DEK is wrapped to each recipient's public key with HPKE (RFC 9180, base mode: DHKEM(X25519, HKDF-SHA256), HKDF-SHA256, AES-256-GCM). Each wrap's `info` is `pv1|<its kid>` and its associated data is the context plus the whole ordered kid list, so an entry that is stripped, reordered or relabelled no longer opens. HPKE and the AEAD come from [hpke-js](https://github.com/dajiaji/hpke-js) (`@hpke/core` 1.10.1, `@hpke/dhkem-x25519` 1.8.1, and the `@hpke/common` 1.13.0 both resolve to, all pinned exactly, hashes in `deno.lock`) and WebCrypto; nothing is hand-rolled.

The context is the canonical text `pv1|app|table|column|row|owner`. Every field must be non-empty, well-formed Unicode and free of `|`; otherwise sealing is refused, so no two contexts share their bytes.

## Format

Keys are typed strings: `pk1.<base64url>` for a public key and `sk1.<base64url>` for a private one. `seal` takes only `pk1.` keys and `open` and `rewrap` only `sk1.` ones, so one half is never mistaken for the other. A sealed value is a string of base64url (no padding) fields joined by `.`:

```
pv1.<n>.<kid>.<enc>.<wrapped>[.<kid>.<enc>.<wrapped>...].<iv>.<ct>
```

`n` is the recipient count; each recipient has its kid, its HPKE encapsulated key and its wrapped DEK; `iv` is the 96-bit GCM nonce and `ct` the ciphertext with its tag. A kid is `[a-z0-9_-]+@<int>`: a name and a version.

## API (`vault.ts`)

- `generateKeyPair(kid)` returns `{kid, publicKey, privateKey}`. For tools; an app never calls it at run time.
- `seal({recipients: [{kid, publicKey}], context, plaintext})` returns the string. Needs public keys only.
- `open({key: {kid, privateKey}, context, sealed})` returns bytes. Any failure (wrong key, kid absent, wrong context, tampering, malformed input) is the same `VaultError("cannot open")`.
- `rewrap({key, context, sealed, recipients})` returns a new string with the same DEK, iv and ciphertext, wrapped to the new recipients.
- `kidsOf(sealed)` lists the kids without decrypting.

A plaintext is at most `MAX_PLAINTEXT` (1 MiB), and `open` refuses longer input before parsing it. `rewrap` checks the new recipients before it opens anything. The DEK is never returned or logged, and is zeroed after use. The module imports the two hpke-js packages as `npm:` specifiers (Deno); Node users pin all three packages in their own lockfile, map the two imports to them, and run the rest unchanged, since it uses only WebCrypto and `Uint8Array`.

## Rotation

To add or remove a key, `rewrap` every value with a key that can still open it and the new recipient set. The data is not re-encrypted, so rotation is cheap and a writer needs nothing. A removed key stops opening the rewrapped value; copies of the old value it could open stay readable to it, so a compromised key also needs the data re-sealed with a new DEK.

## Design in CUE (`vault.cue`)

An app writes `vault: #Vault & {...}`: `keys` (kid to public key) and `sealed` (a name to `#Sealed`: table, column, the column that names the owner, recipient kids, writers, readers). A recipient that is not in `keys` is an error. No definition has a field for a private key. The emitter holds the spec to `#Vault` even if the app forgot to, and refuses any value that is an `sk1.` key. `deno run -A vault/emit.ts <cue dir> <out.js>` writes the public part to JS for the app's `generate`.

Cases are in `tests/unit/vault.cue`, on test-only keys in `tests/unit/vault.js`.

## pv2: post-quantum hybrid (experimental)

`pv2` wraps the DEK with HPKE over X-Wing, the X25519 + ML-KEM-768 hybrid KEM (`@hpke/hybridkem-x-wing` 0.7.1 and `mlkem`, pinned exactly, hashes in `deno.lock`), with the same HKDF-SHA256 and AES-256-GCM. It is the `MLKEM768-X25519` suite of draft-ietf-hpke-pq (codepoint 0x647a), a draft and not yet an RFC, in a 0.x library: it is experimental, never the default, and held back by `experimental: pv2` in the spec (a `pk2.` key is an error while it is false). The flag gates only which keys and specs are accepted: `seal`, `open` and `rewrap` in `vault.ts` never read it, so a pk2 key handed to them directly works, and a value already sealed as pv2 opens whatever the flag says. Its keys are `pk2.` (1216 bytes) and `sk2.` (32 bytes, a seed); a value is `pv2.<n>.<kid>.<enc>.<wrapped>[...].<iv>.<ct>` with a 1120-byte `enc`, so a value grows by about 1.6 KB per recipient. One value's recipients share a format; `seal` refuses a mix. `rewrap` may go pv1 to pv2 (the data, iv and ciphertext are unchanged: the data's context tag stays `pv1|...` in both formats), never back. `generateKeyPair(kid, "pv2")` makes a pair. The X-Wing KEM is checked against draft-ietf-hpke-pq's 0x647a known answer (`tests/unit/vault_xwing_kat.cue`), and the full suite with AES-256-GCM on that key.
