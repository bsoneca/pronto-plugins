package unit

import "github.com/bsoneca/pronto-plugins/vault"

// pronto-vault (vault/README.md): envelope encryption on three fixed TEST-ONLY keys a, b and c
// (tests/unit/vault.js). Every failure to open is the same "cannot open".
_vctx: {app: *"bonk" | string, table: *"profiles" | string, column: *"email" | string, row: *"r1" | string, owner: *"u1" | string}
_vmsg: "ana@example.com"
_vbytes: [0, 1, 2, 254, 255, 128]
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
_vspec: vault.#Vault & {
	keys: {
		"test-a@1": publicKey: "p7o7E2M5LPZ38MsLkHdJ2x7BcWhK4SpJiSx6FBJZASw"
		"test-b@1": publicKey: "JgWoZLT93wTOcAL8k2AxxEhSRb65aIVQljq_NQml8F4"
	}
	sealed: email: {table: "profiles", column: "email", owner: "user_id", recipients: ["test-a@1", "test-b@1"], writers: ["api"], readers: ["mailer"]}
}

cases: "vault: the emitted public spec holds the keys and the fields, and no private key": {
	suite: "vault"
	steps: [
		{call: "vault.emitted", args: [_vspec], matches: "export const vault = \\{"},
		{keep: "js"},
		{use: "js", matches: "p7o7E2M5LPZ38MsLkHdJ2x7BcWhK4SpJiSx6FBJZASw"},
		{use: "js", matches: "\"recipients\": \\[\\s*\"test-a@1\""},
		{use: "js", matches: "^(?![\\s\\S]*(?i:private))", why: "the word appears nowhere in it"},
		{call: "vault.emitRefuses", args: [{keys: {"k@1": {publicKey: "x", privateKey: "y"}}}], expect: true, why: "a spec that names a private key is refused by the emitter too"},
		{call: "vault.emitRefuses", args: [_vspec], expect: false},
	]
}
