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

// A public key, base64url without padding: `pk1.` an X25519 key (32 bytes), or `pk2.` an X-Wing key (1216 bytes;
// pv2, experimental, held back by `experimental: pv2`; 1622 characters after the prefix, counted apart from the pattern: RE2 repeats at most 1000). A private key is `sk1.` or `sk2.`, and has no place here.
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

	// pv2 (X-Wing) is experimental: a pk2 key is an error until the app turns it on.
	experimental: pv2: *false | bool
	_pk2: [for k, v in keys if v.publicKey =~ "^pk2\\." {k}]
	if !experimental.pv2 {_pk2: []}

	// One sealed field's recipients share a format: a value is pv1 or pv2, never both.
	_mixed: [for n, s in sealed if len([for r in s.recipients if keys[r].publicKey =~ "^pk1\\." {r}]) > 0 && len([for r in s.recipients if keys[r].publicKey =~ "^pk2\\." {r}]) > 0 {n}]
	_mixed: []

	// Every recipient of a sealed field is a key of the app.
	_missing: [for _, s in sealed for r in s.recipients if keys[r] == _|_ {r}]
	_missing: []
}
