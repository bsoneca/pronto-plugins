package unit

import (
	"list"
	"github.com/bsoneca/pronto-plugins/vault"
)

// pronto-vault (vault/README.md): envelope encryption on three fixed TEST-ONLY keys a, b and c
// (tests/unit/vault.js). Every failure to open is the same "cannot open".
_vctx:      {app: *"bonk" | string, table: *"profiles" | string, column: *"email" | string, row: *"r1" | string, owner: *"u1" | string}
_vmsg:      "ana@example.com"
_vbytes:    [0, 1, 2, 254, 255, 128]
_vopenFail: "^cannot open$"

cases: "vault: a string and bytes seal to one recipient and open again": {
	suite: "vault"
	steps: [
		{call: "vault.sealTo", args: [["a"], _vctx, _vmsg], matches: "^pv1\\.1\\.test-a@1\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+$"},
		{keep: "s"},
		{call: "vault.openText", args: ["a", _vctx, "$s"], expect: _vmsg},
		{call: "vault.sealBytes", args: [["a"], _vctx, _vbytes]},
		{keep: "b"},
		{call: "vault.openBytes", args: ["a", _vctx, "$b"], expect: _vbytes},
		{call: "vault.sealTo", args: [["a"], _vctx, ""], why: "an empty value seals too"},
		{keep: "e"},
		{call: "vault.openText", args: ["a", _vctx, "$e"], expect: ""},
	]
}

cases: "vault: each of two recipients opens alone; a third key does not": {
	suite: "vault"
	steps: [
		{call: "vault.sealTo", args: [["a", "b"], _vctx, _vmsg]},
		{keep: "s"},
		{call: "vault.openText", args: ["a", _vctx, "$s"], expect: _vmsg},
		{call: "vault.openText", args: ["b", _vctx, "$s"], expect: _vmsg},
		{call: "vault.openText", args: ["c", _vctx, "$s"], throws: _vopenFail, why: "its kid is not in the value"},
	]
}

cases: "vault: a key under another kid's name cannot open the value": {
	suite: "vault"
	steps: [
		{call: "vault.sealTo", args: [["a", "b"], _vctx, _vmsg]},
		{keep: "s"},
		{call: "vault.openText", args: ["c", _vctx, "$s"], throws: _vopenFail},
		{call: "vault.reprefix", args: ["$s", "pv1.2.test-a@1", "pv1.2.test-c@1"], why: "a's entry labelled as c's: c's key does not unwrap it"},
		{keep: "relabelled"},
		{call: "vault.openText", args: ["c", _vctx, "$relabelled"], throws: _vopenFail},
	]
}

// Each field of the context is bound: a value moved to another app, table, column, row or owner is refused.
for f in ["app", "table", "column", "row", "owner"] {
	cases: "vault: a value read under another \(f) is refused": {
		suite: "vault"
		steps: [
			{call: "vault.sealTo", args: [["a"], _vctx, _vmsg]},
			{keep: "s"},
			{call: "vault.openText", args: ["a", _vctx & {(f): "other"}, "$s"], throws: _vopenFail},
			{call: "vault.openText", args: ["a", _vctx, "$s"], expect: _vmsg, why: "and under its own context it still opens"},
		]
	}
}

// One altered byte anywhere is refused: the data, its iv, and each recipient's wrapped key.
for p in ["ct", "iv", "enc", "wrapped"] {
	cases: "vault: a changed byte in \(p) is refused": {
		suite: "vault"
		steps: [
			{call: "vault.sealTo", args: [["a"], _vctx, _vmsg]},
			{keep: "s"},
			{call: "vault.flip", args: ["$s", p]},
			{keep: "bad"},
			{call: "vault.openText", args: ["a", _vctx, "$bad"], throws: _vopenFail},
		]
	}
}

cases: "vault: truncated, malformed and v1-prefixed input is refused": {
	suite: "vault"
	steps: [
		{call: "vault.sealTo", args: [["a"], _vctx, _vmsg]},
		{keep: "s"},
		{call: "vault.truncate", args: ["$s", 5]},
		{keep: "t"},
		{call: "vault.openText", args: ["a", _vctx, "$t"], throws: _vopenFail, why: "a short ciphertext"},
		{call: "vault.dropField", args: ["$s"]},
		{keep: "d"},
		{call: "vault.openText", args: ["a", _vctx, "$d"], throws: _vopenFail, why: "a field missing"},
		{call: "vault.reprefix", args: ["$s", "pv1", "v1"]},
		{keep: "old"},
		{call: "vault.openText", args: ["a", _vctx, "$old"], throws: _vopenFail},
		{call: "vault.kids", args: ["$old"], throws: "malformed"},
		{call: "vault.openText", args: ["a", _vctx, ""], throws: _vopenFail},
		{call: "vault.openText", args: ["a", _vctx, "pv1.0.x.y"], throws: _vopenFail},
		{call: "vault.openText", args: ["a", _vctx, "pv1.9999999999.a"], throws: _vopenFail},
		{call: "vault.kids", args: ["pv1.1.NOT A KID.AA.AA.AA.AA"], throws: "malformed"},
		{call: "vault.kids", args: ["not a sealed value"], throws: "malformed"},
	]
}

// A context field that is empty or holds `|` is refused when sealing, so two contexts never share their bytes.
for f in ["app", "table", "column", "row", "owner"] {
	cases: "vault: an empty or piped \(f) is refused": {
		suite: "vault"
		steps: [
			{call: "vault.sealTo", args: [["a"], _vctx & {(f): ""}, _vmsg], throws: "invalid context"},
			{call: "vault.sealTo", args: [["a"], _vctx & {(f): "x|y"}, _vmsg], throws: "invalid context"},
			{call: "vault.sealTo", args: [["a"], _vctx & {(f): "|"}, _vmsg], throws: "invalid context"},
		]
	}
}

cases: "vault: the recipients are checked when sealing": {
	suite: "vault"
	steps: [
		{call: "vault.sealTo", args: [[], _vctx, _vmsg], throws: "invalid recipients"},
		{call: "vault.sealTo", args: [["a", "a"], _vctx, _vmsg], throws: "duplicate recipient"},
	]
}

cases: "vault: rewrap changes the recipients and keeps the data and the plaintext": {
	suite: "vault"
	steps: [
		{call: "vault.sealTo", args: [["a", "b"], _vctx, _vmsg]},
		{keep: "s"},
		{call: "vault.rewrapTo", args: ["a", _vctx, "$s", ["b", "c"]]},
		{keep: "r"},
		{call: "vault.kids", args: ["$r"], expect: ["test-b@1", "test-c@1"]},
		{call: "vault.sameData", args: ["$s", "$r"], expect: true, why: "the iv and the ciphertext are the same: no data re-encrypted"},
		{call: "vault.openText", args: ["b", _vctx, "$r"], expect: _vmsg},
		{call: "vault.openText", args: ["c", _vctx, "$r"], expect: _vmsg},
		{call: "vault.openText", args: ["a", _vctx, "$r"], throws: _vopenFail, why: "the old key is out of the new set"},
	]
}

cases: "vault: rewrap is refused to a key that cannot open, or under another context": {
	suite: "vault"
	steps: [
		{call: "vault.sealTo", args: [["a"], _vctx, _vmsg]},
		{keep: "s"},
		{call: "vault.rewrapTo", args: ["c", _vctx, "$s", ["c"]], throws: _vopenFail},
		{call: "vault.rewrapTo", args: ["a", _vctx & {row: "r2"}, "$s", ["b"]], throws: _vopenFail},
	]
}

cases: "vault: kidsOf lists the kids without a key": {
	suite: "vault"
	steps: [
		{call: "vault.sealTo", args: [["c", "a", "b"], _vctx, _vmsg]},
		{keep: "s"},
		{call: "vault.kids", args: ["$s"], expect: ["test-c@1", "test-a@1", "test-b@1"]},
	]
}

cases: "vault: two seals of the same plaintext differ": {
	suite: "vault"
	steps: [
		{call: "vault.differs", args: [["a", "b"], _vctx, _vmsg], expect: true, why: "a fresh DEK, a fresh iv and fresh HPKE ephemeral keys each time"},
	]
}

// The emitted spec: the app's public part, never a private key.
_vraw: {
	// These cases run on pv1 keys: the explicit legacy escape (pv2 is the default).
	minFormat: "pv1"
	keys: {
		"test-a@1": publicKey: "pk1.p7o7E2M5LPZ38MsLkHdJ2x7BcWhK4SpJiSx6FBJZASw"
		"test-b@1": publicKey: "pk1.JgWoZLT93wTOcAL8k2AxxEhSRb65aIVQljq_NQml8F4"
	}
	sealed: email: {table: "profiles", column: "email", owner: "user_id", recipients: ["test-a@1", "test-b@1"], writers: ["api"], readers: ["mailer"]}
}
_vspec: vault.#Vault & _vraw
// Specs the emitter must refuse: a field #Vault does not have, and a recipient with no key.
_vextra: {minFormat: "pv1", keys: {"test-a@1": {publicKey: _vraw.keys["test-a@1"].publicKey, extra: "x"}}, sealed: _vraw.sealed}
_vnokey: {minFormat: "pv1", keys: _vraw.keys, sealed: email: {table: "profiles", column: "email", owner: "user_id", recipients: ["test-a@1", "test-z@1"], writers: [], readers: []}}

cases: "vault: the emitted public spec holds the keys and the fields, and no private key": {
	suite: "vault"
	steps: [
		{call: "vault.emitted", args: [_vspec], matches: "export const vault = \\{"},
		{keep: "js"},
		{use: "js", matches: "pk1.p7o7E2M5LPZ38MsLkHdJ2x7BcWhK4SpJiSx6FBJZASw"},
		{use: "js", matches: "\"recipients\": \\[\\s*\"test-a@1\""},
		{use: "js", matches: "^(?![\\s\\S]*(?i:private))", why: "the word appears nowhere in it"},
		{call: "vault.emitRefuses", args: [{keys: {"k@1": {publicKey: "sk1.p7o7E2M5LPZ38MsLkHdJ2x7BcWhK4SpJiSx6FBJZASw"}}}], expect: true, why: "a private key as a value is refused, whatever its field is called"},
		{call: "vault.emitRefuses", args: [_vspec], expect: false},
		{call: "vault.emitRefusesChecked", args: [_vextra], expect: true, why: "held to #Vault even when the app forgot it: a field the definition does not have is refused"},
		{call: "vault.emitRefusesChecked", args: [_vnokey], expect: true, why: "a recipient without a key"},
		{call: "vault.emitRefusesChecked", args: [_vspec], expect: false},
	]
}

cases: "vault: a private key is not a public one, and the reverse": {
	suite: "vault"
	steps: [
		{call: "vault.sealWithPrivate", args: ["a", _vctx, _vmsg], throws: "invalid public key", why: "sk1 where pk1 is expected"},
		{call: "vault.sealTo", args: [["a"], _vctx, _vmsg]},
		{keep: "s"},
		{call: "vault.openWithPublic", args: ["a", _vctx, "$s"], throws: _vopenFail, why: "pk1 where sk1 is expected"},
		{call: "vault.rewrapTo", args: ["a", _vctx, "$s", ["b"]]},
	]
}

cases: "vault: a stripped or reordered entry fails: the header is bound": {
	suite: "vault"
	steps: [
		{call: "vault.sealTo", args: [["a", "b"], _vctx, _vmsg]},
		{keep: "s"},
		{call: "vault.strip", args: ["$s", 0]},
		{keep: "onlyB"},
		{call: "vault.openText", args: ["b", _vctx, "$onlyB"], throws: _vopenFail, why: "a's entry removed: b's wrap was made for the pair"},
		{call: "vault.strip", args: ["$s", 1]},
		{keep: "onlyA"},
		{call: "vault.openText", args: ["a", _vctx, "$onlyA"], throws: _vopenFail},
		{call: "vault.reorder", args: ["$s"]},
		{keep: "swapped"},
		{call: "vault.openText", args: ["a", _vctx, "$swapped"], throws: _vopenFail},
		{call: "vault.openText", args: ["b", _vctx, "$swapped"], throws: _vopenFail},
		{call: "vault.openText", args: ["a", _vctx, "$s"], expect: _vmsg, why: "the original still opens"},
	]
}

cases: "vault: a context that is not well formed text is refused": {
	suite: "vault"
	steps: [
		{call: "vault.sealLoneSurrogate", args: ["a", _vctx], throws: "invalid context", why: "a lone surrogate"},
	]
}

cases: "vault: oversize input and plaintext are refused": {
	suite: "vault"
	steps: [
		{call: "vault.oversize", args: [3000000]},
		{keep: "over"},
		{call: "vault.openText", args: ["a", _vctx, "$over"], throws: _vopenFail},
		{call: "vault.kids", args: ["$over"], throws: "malformed"},
		{call: "vault.oversizePlaintext", args: ["a", _vctx], throws: "invalid plaintext"},
		{call: "vault.maxPlaintextWorks", args: ["a", _vctx], expect: 1048576, why: "exactly the limit seals and opens"},
	]
}

cases: "vault: rewrap judges the new recipients before it opens anything": {
	suite: "vault"
	steps: [
		{call: "vault.sealTo", args: [["a"], _vctx, _vmsg]},
		{keep: "s"},
		{call: "vault.rewrapBadRecipients", args: ["a", _vctx, "$s", []], throws: "invalid recipients"},
		{call: "vault.rewrapBadRecipients", args: ["c", _vctx, "$s", []], throws: "invalid recipients", why: "the same with a key that cannot open: no oracle"},
		{call: "vault.rewrapBadRecipients", args: ["c", _vctx, "bad", [{kid: "x", publicKey: "pk1.AA"}]], throws: "invalid kid"},
		{call: "vault.rewrapBadRecipients", args: ["a", _vctx, "$s", [{kid: "k@1", publicKey: "sk1.p7o7E2M5LPZ38MsLkHdJ2x7BcWhK4SpJiSx6FBJZASw"}]], throws: "invalid public key"},
	]
}

// Hardening (PRONTO-3594): a private key is found wherever it hides, and the spec's shape is bounded.
_vk65:   {for i in list.Range(0, 65, 1) {"test-n@\(i)": publicKey: _vraw.keys["test-a@1"].publicKey}}
_vfield: {table: "profiles", column: "email", owner: "user_id", writers: [], readers: []}

cases: "vault: a private key hidden in a longer string, a key name or a label is refused": {
	suite: "vault"
	steps: [
		{call: "vault.emitRefuses", args: [{note: "the key is sk1.p7o7E2M5LPZ38MsLkHdJ2x7BcWhK4SpJiSx6FBJZASw, keep it"}], expect: true, why: "inside a longer string"},
		{call: "vault.emitRefuses", args: [{"sk1.p7o7E2M5LPZ38MsLkHdJ2x7BcWhK4SpJiSx6FBJZASw": "x"}], expect: true, why: "as an object key"},
		{call: "vault.emitRefuses", args: [{sealed: {"__proto__": {x: 1}}}], expect: true, why: "a __proto__ label"},
		{call: "vault.emitRefuses", args: [{note: "risk1.x is not a key, nor is task2.y"}], expect: false, why: "the word boundary"},
	]
}

cases: "vault: a spec with repeated recipients, too many, or an odd field name is refused": {
	suite: "vault"
	steps: [
		{call: "vault.emitRefusesChecked", args: [{minFormat: "pv1", keys: _vraw.keys, sealed: email: _vfield & {recipients: ["test-a@1", "test-a@1"]}}], expect: true, why: "the same recipient twice"},
		{call: "vault.emitRefusesChecked", args: [{minFormat: "pv1", keys: _vk65, sealed: email: _vfield & {recipients: [for k, _ in _vk65 {k}]}}], expect: true, why: "65 recipients"},
		{call: "vault.emitRefusesChecked", args: [{minFormat: "pv1", keys: _vk65, sealed: email: _vfield & {recipients: list.Slice([for k, _ in _vk65 {k}], 0, 64)}}], expect: false, why: "64 recipients are fine"},
		{call: "vault.emitRefusesChecked", args: [{minFormat: "pv1", keys: _vraw.keys, sealed: Email: _vfield & {recipients: ["test-a@1"]}}], expect: true, why: "a label that is not lowercase"},
	]
}

cases: "vault: redact hides every private key in a text": {
	suite: "vault"
	steps: [
		{call: "vault.redacts", args: ["bad value \"sk1.p7o7E2M5LPZ38MsLkHdJ2x7BcWhK4SpJiSx6FBJZASw\" and sk12.AAAA_-b"], expect: "bad value \"sk?.<redacted>\" and sk?.<redacted>"},
		{call: "vault.redacts", args: ["risk1.abc is over-redacted, pk1.abc stays"], expect: "risk?.<redacted> is over-redacted, pk1.abc stays", why: "no word boundary: cue prints an escape literally, so the key can follow a letter"},
		{call: "vault.redacts", args: ["bad \\nsk1.p7o7E2M5LPZ38MsLkHdJ2x7BcWhK4SpJiSx6FBJZASw and \\tsk1.AAAA"], expect: "bad \\nsk?.<redacted> and \\tsk?.<redacted>"},
	]
}

cases: "vault: emit.ts reports a misplaced private key without printing it": {
	suite: "vault"
	steps: [
		{call: "vault.emitMainStderr", args: [], matches: "^FAILED: [\\s\\S]*sk\\?\\.<redacted>"},
		{keep: "err"},
		{use: "err", matches: "^(?![\\s\\S]*sk1\\.)", why: "no key in what it printed"},
		{call: "vault.emitMainStderr", args: ["\\n"], matches: "^FAILED: [\\s\\S]*sk\\?\\.<redacted>", why: "cue prints an escape literally: the key follows a letter"},
		{keep: "errNl"},
		{use: "errNl", matches: "^(?![\\s\\S]*sk1\\.)"},
		{call: "vault.emitMainStderr", args: ["\\t"], matches: "^FAILED: [\\s\\S]*sk\\?\\.<redacted>"},
		{keep: "errTab"},
		{use: "errTab", matches: "^(?![\\s\\S]*sk1\\.)"},
	]
}

// Where the keys are read from (PRONTO-3597): keySource, and vault/keys.ts.
_vsrc: {
	"ref+vault://secret/a#k":              {key: "a"}
	"ref+sops://vault.enc.yaml#/test-b@1": {key: "b"}
	"ref+sops://vault.enc.yaml#/test-c@1": {key: "c"}
}
_vsrcBase: {minFormat: "pv1", keys: _vraw.keys, sealed: _vraw.sealed}
_vsrcSpec: _vsrcBase & {keySource: "test-a@1": "ref+vault://secret/a#k"}

cases: "vault: keys.ts resolves only the kids a reader's fields are wrapped to": {
	suite: "vault"
	steps: [
		{call: "vault.resolve", args: ["mailer", _vsrc], expect: ["test-a@1 ok", "test-b@1 ok"]},
		{call: "vault.resolve", args: ["other", _vsrc], expect: ["test-c@1 ok"]},
		{call: "vault.resolve", args: ["nobody", _vsrc], expect: [], why: "a reader of no field gets no key"},
		{call: "vault.resolve", args: ["other", {"ref+sops://vault.enc.yaml#/test-c@1": {key: "c"}}], expect: ["test-c@1 ok"], why: "the other kids' refs are never read"},
	]
}

cases: "vault: keys.ts also resolves the kids a reader's field moves to (next) and still opens (opens)": {
	suite: "vault"
	steps: [
		{call: "vault.resolveMove", args: ["mailer", _vsrc], expect: ["test-a@1", "test-b@1", "test-c@1"], why: "recipients a, next b, opens c"},
		{call: "vault.resolveMove", args: ["nobody", _vsrc], expect: []},
	]
}

cases: "vault: keys.ts refuses a value that is not a private key, without printing it": {
	suite: "vault"
	steps: [
		{call: "vault.resolve", args: ["other", {"ref+sops://vault.enc.yaml#/test-c@1": {raw: "hunter2-not-a-key"}}], throws: "key test-c@1: ref\\+sops://vault.enc.yaml#/test-c@1 does not hold a private key$"},
		{call: "vault.resolve", args: ["other", {"ref+sops://vault.enc.yaml#/test-c@1": {raw: "pk1.JgWoZLT93wTOcAL8k2AxxEhSRb65aIVQljq_NQml8F4"}}], throws: "does not hold a private key$", why: "a public key is no private key"},
	]
}

cases: "vault: keys.ts refuses a private key that does not pair with its public key": {
	suite: "vault"
	steps: [
		{call: "vault.resolve", args: ["other", {"ref+sops://vault.enc.yaml#/test-c@1": {key: "a"}}], throws: "key test-c@1: .* does not match its public key$"},
	]
}

cases: "vault: keys.ts reports a failing ref by its kid, with the key redacted": {
	suite: "vault"
	steps: [
		{call: "vault.resolve", args: ["other", {"ref+sops://vault.enc.yaml#/test-c@1": {fail: "decrypt failed near sk1.p7o7E2M5LPZ38MsLkHdJ2x7BcWhK4SpJiSx6FBJZASw"}}], throws: "key test-c@1: cannot read ref\\+sops://vault.enc.yaml#/test-c@1: decrypt failed near sk\\?\\.<redacted>$"},
		{call: "vault.resolve", args: ["other", {}], throws: "key test-c@1: cannot read"},
	]
}

cases: "vault: a key source must be a vals reference to a store, on a known key, with no whitespace": {
	suite: "vault"
	steps: [
		{call: "vault.emitRefusesChecked", args: [_vsrcBase & {keySource: "test-a@1": "ref+echo://hunter2"}], expect: true, why: "ref+echo puts the key in the spec"},
		{call: "vault.emitRefusesChecked", args: [_vsrcBase & {keySource: "test-z@1": "ref+vault://secret/z#k"}], expect: true, why: "a source for a kid that has no key"},
		{call: "vault.emitRefusesChecked", args: [_vsrcBase & {keySource: "test-a@1": "ref+vault://secret/a b"}], expect: true, why: "whitespace"},
		{call: "vault.emitRefusesChecked", args: [_vsrcBase & {keySource: "test-a@1": "ref+vault://secret/a|b"}], expect: true, why: "a pipe"},
		{call: "vault.emitRefusesChecked", args: [_vsrcSpec], expect: false},
		{call: "vault.emittedHasRef", args: [_vsrcSpec], expect: false, why: "the page's and the services' JS never holds where a key is read from"},
	]
}

// A key source is held to the rule that no vals option fits (PRONTO-3597): in the spec, and again in keys.ts for a spec nobody vetted.
_vloose: {
	"a vals query that sends a token to any host":       "ref+vault://secret/a?address=https://evil.example&token_env=VAULT_TOKEN#/k"
	"a token_file":                                      "ref+vault://secret/a?token_file=/etc/passwd#/k"
	"a vault auth option":                               "ref+vault://secret/a?auth_method=approle&role_id=x#/k"
	"a gcpsecrets option other than version":            "ref+gcpsecrets://proj/secret?address=https://evil.example"
	"a sops query":                                      "ref+sops://vault.enc.yaml?key_type=base64#/k"
	"an absolute sops path":                             "ref+sops:///etc/vault.enc.yaml#/k"
	"a sops path that climbs":                           "ref+sops://../vault.enc.yaml#/k"
	"a sops path that climbs inside":                    "ref+sops://a/../../vault.enc.yaml#/k"
	"a sops file that is not an .enc.yaml or .enc.json": "ref+sops://secrets.txt#/k"
	"ref+echo":                                          "ref+echo://hunter2"
	"ref+file":                                          "ref+file:///etc/passwd"
	"ref+envsubst":                                      "ref+envsubst://$HOME"
	"ref+exec":                                          "ref+exec://rm"
}
for what, ref in _vloose {
	cases: "vault: a key source with \(what) is refused, in the spec and in keys.ts": {
		suite: "vault"
		steps: [
			{call: "vault.emitRefusesChecked", args: [_vsrcBase & {keySource: "test-a@1": ref}], expect: true},
			{call: "vault.resolveWithSource", args: [ref], throws: "key test-c@1: its source is not an allowed reference$", why: "keys.ts holds a spec nobody vetted to the same rule, and never runs vals"},
		]
	}
}

cases: "vault: the key sources vals can read, that no option reaches, are allowed": {
	suite: "vault"
	steps: [
		{call: "vault.emitRefusesChecked", args: [_vsrcBase & {keySource: "test-a@1": "ref+gcpsecrets://proj-1/secret_a?version=3#/yaml/key"}], expect: false},
		{call: "vault.emitRefusesChecked", args: [_vsrcBase & {keySource: "test-a@1": "ref+gcpsecrets://proj-1/secret_a"}], expect: false},
		{call: "vault.emitRefusesChecked", args: [_vsrcBase & {keySource: "test-a@1": "ref+vault://kv/app/keys#/test_a"}], expect: false},
		{call: "vault.emitRefusesChecked", args: [_vsrcBase & {keySource: "test-a@1": "ref+sops://secrets/vault.enc.json#/a/b"}], expect: false},
	]
}

cases: "vault: the keys.ts program prints only the keys, runs vals from the spec's directory and redacts its stderr": {
	suite: "vault"
	steps: [
		{call: "vault.keysCli", args: ["ok"], expect: {code: 0, stdoutIsOnlyTheJson: true, keys: ["test-a@1 ok"], stderrHasKey: false, stderrRedacted: false, cwdIsTheSpecDir: true, args: "get -- ref+sops://vault.enc.yaml#/test-a@1"}},
		{call: "vault.keysCli", args: ["fail"], expect: {code: 1, stdoutIsOnlyTheJson: false, keys: null, stderrHasKey: false, stderrRedacted: true, cwdIsTheSpecDir: true, args: "get -- ref+sops://vault.enc.yaml#/test-a@1"}},
	]
}
