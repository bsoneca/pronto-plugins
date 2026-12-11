// The vault's design, written once (README.md): which fields of an app are sealed, to whom, and
// the public keys. An app writes `vault: #Vault & {...}`; `deno run -A vault/emit.ts <dir> <out.js>`
// emits its public part to JS. There is no field for a private key anywhere: the definitions are
// closed, so one written here is an error, and the emitter refuses one too.
package vault

import "list"

// A key id: a name and a version, `app-key@3`.
#Kid: =~"^[a-z0-9_-]{1,56}@[0-9]{1,6}$"

// An X25519 public key, `pk1.` and base64url without padding. A private key is `sk1.`, and has no place here.
#PublicKey: =~"^pk1\\.[A-Za-z0-9_-]{43}$"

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

	// Every recipient of a sealed field is a key of the app.
	_missing: [for _, s in sealed for r in s.recipients if keys[r] == _|_ {r}]
	_missing: []
}
