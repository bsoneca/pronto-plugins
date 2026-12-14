// The vault's design, written once (README.md): which fields of an app are sealed, to whom, and
// the public keys. An app writes `vault: #Vault & {...}`; `deno run -A vault/emit.ts <dir> <out.js>`
// emits its public part to JS. There is no field for a private key anywhere: the definitions are
// closed, so one written here is an error, and the emitter refuses one too.
package vault

import (
	"list"
	"strings"
)

// A key id: a name and a version, `app-key@3`.
#Kid: =~"^[a-z0-9_-]{1,56}@[0-9]{1,6}$"

// A public key, base64url without padding: `pk1.` an X25519 key (32 bytes; pv1, open-only: a value is no longer
// sealed to it unless the app says `minFormat: "pv1"`), or `pk2.` an X-Wing key (1216 bytes; pv2, the default;
// 1622 characters after the prefix, counted apart from the pattern: RE2 repeats at most 1000). A private key is `sk1.` or `sk2.`, and has no place here.
#PublicKey: =~"^pk1\\.[A-Za-z0-9_-]{43}$" | (=~"^pk2\\.[A-Za-z0-9_-]+$" & strings.MinRunes(1626) & strings.MaxRunes(1626))

// Where a private key is read from, as a vals reference (github.com/helmfile/vals): a secret store the
// reader's runtime already has. Only these three, written so that no vals option fits: no query (so no
// `address`, `token_file` or `auth_*`, which send a token or a local file to any host; gcpsecrets keeps its
// `version`), no absolute path, no `..`, and never echo, file, envsubst or exec. keys.ts reads the two
// patterns below from here (vault/emit.ts refRules), so they are written once.
//   sops:        ref+sops://<relative path>.enc.yaml|.json#/<key>
//   vault:       ref+vault://<kv path>#/<field>
//   gcpsecrets:  ref+gcpsecrets://<project>/<secret>[?version=<n>][#/<key>]
refRules: {
	allow: "^ref\\+(sops://[A-Za-z0-9_][A-Za-z0-9_./-]*\\.enc\\.(yaml|json)#/[a-z0-9_@/-]+|vault://[A-Za-z0-9_/-]+#/?[A-Za-z0-9_-]+|gcpsecrets://[a-z0-9-]+/[A-Za-z0-9_-]+(\\?version=[0-9]+)?(#/[A-Za-z0-9_/-]+)?)$"
	deny:  "\\.\\."
}
#Ref: =~refRules.allow & !~refRules.deny

#Recipient: {
	kid:       #Kid
	publicKey: #PublicKey
}

// One sealed field: the column holds the sealed value, bound to its row's `owner` column.
#Sealed: {
	table:  =~"^[^|]+$"
	column: =~"^[^|]+$"
	// The column that names the row's owner, which the sealed value is bound to.
	owner: =~"^[^|]+$"
	// The keys it is wrapped to.
	// At least one, no repeats, at most 64 (a value grows with each).
	recipients: [#Kid, ...#Kid] & list.UniqueItems() & list.MaxItems(64)
	// Recipients the app switches to behind its own flag (expand and contract, README.md): listed in `keys`,
	// all of the newest format (pk2 today), and never also a recipient. Nothing is sealed to them until they move to `recipients`.
	next?: [...#Kid] & list.UniqueItems() & list.MaxItems(64)
	// Kids readers still hold to open older values (a pv1 key after the move to pv2): listed in `keys`, any
	// format, never sealed to, so never also a recipient.
	opens?: [...#Kid] & list.UniqueItems() & list.MaxItems(64)
	// The services that write it (they need only the public keys) and read it.
	writers: [...string]
	readers: [...string]
}

#Vault: {
	keys: [#Kid]: {publicKey: #PublicKey}
	// A sealed field's name is a plain lowercase label (never `__proto__`).
	sealed: [=~"^[a-z][a-z0-9_]{0,62}$"]: #Sealed

	// Where each key's private half is read from by a service that holds it: `vault/keys.ts` resolves these.
	// Never emitted to the page's or the services' JS. Defaults to a sops file beside the app.
	keySource: {for k, _ in keys {(k): *"ref+sops://vault.enc.yaml#/\(k)" | #Ref}}
	// A source for a kid that has no key is a typo.
	_orphan: [for k, _ in keySource if keys[k] == _|_ {k}]
	_orphan: []

	// The oldest format a value may be sealed in. pv2 (X-Wing, post-quantum) is the default: a sealed field with a
	// pk1 recipient is an error unless the app says `minFormat: "pv1"`, the explicit legacy escape. A pk1 key may
	// still sit in `keys` and in a field's `opens`: pv1 is open-only.
	minFormat: *"pv2" | "pv1"
	_pk1recip: [for n, s in sealed for r in s.recipients if keys[r].publicKey =~ "^pk1\\." {r}]
	if minFormat == "pv2" {_pk1recip: []}

	// One sealed field's recipients share a format: a value is pv1 or pv2, never both.
	_mixed: [for n, s in sealed if len([for r in s.recipients if keys[r].publicKey =~ "^pk1\\." {r}]) > 0 && len([for r in s.recipients if keys[r].publicKey =~ "^pk2\\." {r}]) > 0 {n}]
	_mixed: []

	// Every recipient of a sealed field is a key of the app.
	_missing: [for _, s in sealed for r in s.recipients if keys[r] == _|_ {r}]
	_missing: []

	// The newest format's key prefix: what `next` holds. A later format (pv3) changes this one line.
	let _newest = "^pk2\\."
	// `next` and `opens` name keys of the app, `next` is of the newest format alone, and neither overlaps `recipients`.
	_missingMore: [for _, s in sealed for k in [if s.next != _|_ {s.next}, if s.opens != _|_ {s.opens}] for r in k if keys[r] == _|_ {r}]
	_missingMore: []
	_nextOld: [for n, s in sealed if s.next != _|_ for r in s.next if keys[r].publicKey !~ _newest {r}]
	_nextOld: []
	_nextOverlap: [for n, s in sealed if s.next != _|_ for r in s.next for x in s.recipients if r == x {r}]
	_nextOverlap: []
	_opensOverlap: [for n, s in sealed if s.opens != _|_ for r in s.opens for x in s.recipients if r == x {r}]
	_opensOverlap: []
}
