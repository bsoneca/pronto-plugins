package unit

// pv2 (vault/vault.ts, the default format): the same cases as pv1 on X-Wing keys, TEST-ONLY d, e and f (tests/unit/vault_pv2.js).
// Keys a, b and c are pv1. The data's context tag stays `pv1|...` in both formats, so a rewrap keeps the iv and the ciphertext.
_v2ok: "^pv2\\.1\\.test-d@1\\.[A-Za-z0-9_-]{1494}\\.[A-Za-z0-9_-]{64}\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+$"

cases: "vault pv2: a string and bytes seal to one recipient and open again": {
	suite: "vault"
	steps: [
		{call: "vaultpv2.sealTo", args: [["d"], _vctx, _vmsg], matches: _v2ok},
		{keep: "s"},
		{call: "vaultpv2.openText", args: ["d", _vctx, "$s"], expect: _vmsg},
		{call: "vaultpv2.sealBytes", args: [["d"], _vctx, _vbytes]},
		{keep: "b"},
		{call: "vaultpv2.openBytes", args: ["d", _vctx, "$b"], expect: _vbytes},
		{call: "vaultpv2.sealTo", args: [["d"], _vctx, ""], why: "an empty value seals too"},
		{keep: "e"},
		{call: "vaultpv2.openText", args: ["d", _vctx, "$e"], expect: ""},
	]
}

cases: "vault pv2: each of two recipients opens alone; a third key does not": {
	suite: "vault"
	steps: [
		{call: "vaultpv2.sealTo", args: [["d", "e"], _vctx, _vmsg]},
		{keep: "s"},
		{call: "vaultpv2.openText", args: ["d", _vctx, "$s"], expect: _vmsg},
		{call: "vaultpv2.openText", args: ["e", _vctx, "$s"], expect: _vmsg},
		{call: "vaultpv2.openText", args: ["f", _vctx, "$s"], throws: _vopenFail},
		{call: "vaultpv2.kids", args: ["$s"], expect: ["test-d@1", "test-e@1"]},
	]
}

for f in ["app", "table", "column", "row", "owner"] {
	cases: "vault pv2: a value read under another \(f) is refused": {
		suite: "vault"
		steps: [
			{call: "vaultpv2.sealTo", args: [["d"], _vctx, _vmsg]},
			{keep: "s"},
			{call: "vaultpv2.openText", args: ["d", _vctx & {(f): "other"}, "$s"], throws: _vopenFail},
			{call: "vaultpv2.openText", args: ["d", _vctx, "$s"], expect: _vmsg},
		]
	}
}

for p in ["ct", "iv", "enc", "wrapped"] {
	cases: "vault pv2: a changed byte in \(p) is refused": {
		suite: "vault"
		steps: [
			{call: "vaultpv2.sealTo", args: [["d"], _vctx, _vmsg]},
			{keep: "s"},
			{call: "vaultpv2.flip", args: ["$s", p]},
			{keep: "bad"},
			{call: "vaultpv2.openText", args: ["d", _vctx, "$bad"], throws: _vopenFail},
		]
	}
}

cases: "vault pv2: a stripped or reordered entry fails, and a value of one format under the other's name or key is refused": {
	suite: "vault"
	steps: [
		{call: "vaultpv2.sealTo", args: [["d", "e"], _vctx, _vmsg]},
		{keep: "s"},
		{call: "vaultpv2.strip", args: ["$s", 0]},
		{keep: "onlyE"},
		{call: "vaultpv2.openText", args: ["e", _vctx, "$onlyE"], throws: _vopenFail},
		{call: "vaultpv2.reorder", args: ["$s"]},
		{keep: "swapped"},
		{call: "vaultpv2.openText", args: ["d", _vctx, "$swapped"], throws: _vopenFail},
		{call: "vaultpv2.reprefix", args: ["$s", "pv2", "pv1"], why: "the entries are the wrong size for pv1"},
		{keep: "asPv1"},
		{call: "vaultpv2.openText", args: ["d", _vctx, "$asPv1"], throws: _vopenFail},
		{call: "vaultpv2.openText", args: ["a", _vctx, "$s"], throws: _vopenFail, why: "a pv1 key on a pv2 value"},
		{call: "vaultpv2.sealTo", args: [["a"], _vctx, _vmsg]},
		{keep: "v1"},
		{call: "vaultpv2.openText", args: ["d", _vctx, "$v1"], throws: _vopenFail, why: "a pv2 key on a pv1 value"},
		{call: "vaultpv2.format", args: ["$v1"], expect: "pv1", why: "pv1 stays the default for pk1 keys"},
	]
}

cases: "vault pv2: mixed recipients, and a private key for a public one, are refused": {
	suite: "vault"
	steps: [
		{call: "vaultpv2.sealMixed", args: [["a", "d"], _vctx], throws: "mixed key formats"},
		{call: "vaultpv2.sealMixed", args: [["d", "a"], _vctx], throws: "mixed key formats"},
		{call: "vaultpv2.sealWithPrivate", args: ["d", _vctx], throws: "invalid public key"},
	]
}

cases: "vault pv2: rewrap pv2 to pv2 keeps the data; pv1 to pv2 keeps it too; pv2 to pv1 is refused": {
	suite: "vault"
	steps: [
		{call: "vaultpv2.sealTo", args: [["d"], _vctx, _vmsg]},
		{keep: "s2"},
		{call: "vaultpv2.rewrapTo", args: ["d", _vctx, "$s2", ["e"]]},
		{keep: "r2"},
		{call: "vaultpv2.sameData", args: ["$s2", "$r2"], expect: true},
		{call: "vaultpv2.openText", args: ["e", _vctx, "$r2"], expect: _vmsg},
		{call: "vaultpv2.openText", args: ["d", _vctx, "$r2"], throws: _vopenFail},
		{call: "vaultpv2.sealTo", args: [["a"], _vctx, _vmsg]},
		{keep: "s1"},
		{call: "vaultpv2.rewrapTo", args: ["a", _vctx, "$s1", ["d"]]},
		{keep: "up"},
		{call: "vaultpv2.format", args: ["$up"], expect: "pv2"},
		{call: "vaultpv2.sameData", args: ["$s1", "$up"], expect: true, why: "the iv and the ciphertext are the same: the data is not re-encrypted"},
		{call: "vaultpv2.openText", args: ["d", _vctx, "$up"], expect: _vmsg},
		{call: "vaultpv2.openText", args: ["a", _vctx, "$up"], throws: _vopenFail},
		{call: "vaultpv2.rewrapTo", args: ["d", _vctx, "$s2", ["a"]], throws: _vopenFail, why: "never back to pv1"},
		{call: "vaultpv2.rewrapTo", args: ["a", _vctx, "$s1", ["b"]], matches: "^pv1\\.", why: "pv1 to pv1 as before"},
	]
}
// pv2 in the spec: the default (pk1 is open-only unless `minFormat: "pv1"`), and one field's recipients share a format.
_v2pkD: "pk2.T1W4nSjMF9cwFdRB3bK4zQMMSEOXFXqTT9tHVWcD53QTN7NncCs6VUEg7CPJz2WdsXEn5CdSpTeyI6e0utGWK9kbA-wX0BIbLaka3aezq5k4dKgDUkTJfXZkLfh6kuuV5mUQebxu3goKpPpj78R-Nxk9a4BxnoM6IHU1tUeL4eIwqBJnXcUUfOam1UPB3eK__5kJRRc6qJlqanhSRScfLcBWIsFwNIjDjJrJ8ASWAyUf82h8weghZKeHp_VfMLC_wPyAlJFl1DMgCQaufHe0IpR2XZrMgSXExZl3RFshtqwMALmDFBeODycNJ0dFi3gQHhZeVFM4rsGlXiXKnlgO9_I3SqqxUYZs_QyFL-SCe9ioJbFEjenKcoXLfYlfr7ZvnHBMhAOfQOiJ3Yiwb_BeA1WPYQwWR4WlXHYLwEQ8K1GeAQDDw0Br-8BI_mBvrrZMssYNMbpnb_lU45jBVUl_i2KtlugzsBce-HULvAOk0IJf1MpfMQsf8dl-KtZvLeG8s7GfRfxYZHYQiBECtikPjdORCRJ4nJgH7ZsaD3xLW5evWssoF0B8FSlDsPdGuRKqkPpU3Ken-rimkAett-ltCURwybaIRttQcrWHzdoYOOY0TbRFw5YoPxaaNYWHTGCHCuoGW5SqXMq-s_Yp9iNwk4kkniLOuOtGYKp0ZwicJBcqY1CZYdkMR5YTYQWdNyNr1EAu2pioLeykz8qPD1ZcinF1ulGRijw8ViNX5pC4y9p5IXuiEhIcU8GMIqM0KnuQ8fd3GGBZQclFNUuf0_Kd_aRI0PVadnrK04nJA2SrWPhtmLPBPepjrzc370M_O7U4j9x6TaWk0ZxVQuvBQyY2m7icb8nI_ZKfIawAz5PMHcoPSNw-MmShdBW_fURKc-RYh7hQ_vdKbJo4TKIOcTTNhjRXvkBpqcjD85Roc7aff7dV0wCzWEAmqiHEaxm2c_EtjQZYLEKYwZddp-y0koiVejHFz-oXgiaAh7lbnvYThVQ7P2AwkRxX1WVN4gu2r9GV40UrfzvEHZeo0shTCmOF5IGrB9tVkKxnttktGcAw0JpOTdCgdDiorjhoy7FlLqcYXjtrSxm6-Vof6ZSwiNiLMoI_-Tw-quxsxRu06pRjOoOBUDhMVAefSgVJf9UJJEcqLkhlIqSPyNGVQOQPALpQq1gen6KZKoeXzGyDkeG96PTPhoKhqrDPXpge_eaT5ooZnqAL6MlFg6ACM7yicTx4CLsMZ4DP-ElTkgcDlSXISXhk16x4OhIzdqC1gGgmm2GvEFkd8zucqnBqs6jHAiwFW-cvUoCA0KQIQIsipRJjLurC3lCJMWKH58qf0jwRA1ccF6ItEJMXMZKgOPOT9qdDnckBU-zK2ZqofNXK-KhisJSp3Nt1n3uYOPwNeYo-GQVXeWcNC2oz5JmkPvwvqpiWjHSDOWF2H5JgoMGJCyelxqNdESfFv8uH8ZZF4zUiiHlGLJwbhIVjc6m6_KNH38TPNPuc5HsBxvdzWdw2DhS_V-U4QeM--GklwrCt2aNA-0SBcRo35EQLhwkXiWnoQo0FIWaAxTIVGHQTEoa7n7UMMChpV1n-depNSNzhD7RowxwxBT_7q6bvgJfEGA-Z9cfhPw"
_v2pkE: "pk2.8sCB07oNewA4m3QhbKCKPfQVUvQ0UgwLLgBR2duEPJS8yOh1mOGpDjLC9BcRgpIGlBlnQWlQtSJBt_aiO3mTO-SL4Blx6oRkMVuz0elyTvapkOUt8mkngVlSdbIU9sxkgLMHUud8U9NadgtZy0lA2cSZfggOfdeW_ohGvUPBG5Mr75G_U1y1tad9zkjAU5ozNgdLW6g35rUg3uAC-1l7BImw3yzHQ_tSVOii7sCUBMcQtcxAjEqbMDeGu9PCfhG4vIlI_-xf5yAXhZps7LkViYChinq94nmpnqMEpPCn1BVZMkMlqqDAchGrwAlNhkE9imhJqKSzD1p6oyt0QnR5TQyY0yi9bceQtgCG3tS2Dqqv8qFG7xwR1uk_QGWUosfPv8duXLKytXQM3tMsPBQOp_UTxskJIVYMLcfE6BkrdfqaDBCo-hNJzowh6As-WmxjHgqDOTmG2Spny3GXyflgPOSRS7c7zClGdYRiVELJuoWTxImh9rhewBsW8jhFQfNvovSyWzYY5glyYWx4wosG8PZEw8WawHFUntIJ0tyx0Qo9psdLLfgDF4Jzm2mb17xgOQkbS0dVvCYHtIOykIe0PiW2_HeI0OeQXgGTl7JfCEGSeDcaeBS6bEJWtBDKYiEDSeVEOJQtBucvcgNZjiwj-5jMyvtrasbO6TQ_xVhWYJA0XOMFWIWgilJdskds-2qTMiGahQEFiSSdIXkSRROpUcYrsHA9RwoWgyVfoUFrYXUpCrRr8UtNTtVuDNyXOkoyHjA7WYgky2OVRFC2yJV1vhgWWXmdHFzGg1N8V-fBtXpCVvQPeNs0pKCUAjh_c1SqF5GOdFYTRVCgHEpL8hatmVI1dEh2DxUjoPa2CiFgzmFBiwl61tJWELJgrWJrHyxjBTCLgSnDDWNtKoO-srpyPDViu2OkX2CKuaBB1pSTDSENuweE1cSNp4UdvUFTNkLGUeOaifrMkwAzQQhCAAucjHDMtTTECAiA2wBF_sW54JIzDEeztouHAeBG96Y6q4Me41t0smHJTvdXQqSqGsm9-xBaH1EOaFFSRyZuqQBktPMdN4ALpKlWRxtLNwS-ngOgEZWc-5gWDHA8H_jMGlWjyAOKX8eTVHBF1xUSdTklocmoUJceeuNK6gehKDmP_zAU3-tU3oxEAdBNJ7BmWmqWmkurAaNAtbgFarHIQXLC0Yc4KUiMqrsNqwfC4-x3xGZh0xGx6FuS3yjINgge_AZI4Gc_NGQUbyVHbOMOlix_kMQvfNKCK8VtfzSrBdUkCMKdglWxG0GX24BmZpEpYvUl4UkThGmBWPi6okRAnUxd3mLHopg4FHIyNvJKbkpsAYLAXRvP_lMMNDKA0tkJgQKwoMpuMPdKiqJmkAaHGqsErVQKurRktpg7u_yIIrihMFe0yyRrqktl0-SZ1SJjkstvfTV7V-ECeBYW0TmDRHlioQJVxsaHMxaLiqOL0Ws0XsIDlAO-ggCYu8aFb0rH6dQIJ2UpQqSpGCQdRHqmwWZAg_UFc4p-QMkQ0AMPYOC-ZjApDR9t53rp-cWrC0vMi6HpsCAdxb2zwYPh7WlXcVJlBBu9Q5gygMcFeWPFHmqvVF_3LkxtOqgYCNmMy6IkLXNhEg"
_v2base: {
	keys: {
		"test-d@1": publicKey: _v2pkD
		"test-e@1": publicKey: _v2pkE
		"test-a@1": publicKey: "pk1.p7o7E2M5LPZ38MsLkHdJ2x7BcWhK4SpJiSx6FBJZASw"
	}
	sealed: email: {table: "profiles", column: "email", owner: "user_id", recipients: ["test-d@1", "test-e@1"], writers: [], readers: []}
}

_vf: {table: "profiles", column: "email", owner: "user_id", writers: [], readers: []}
_v2spec: {keys: _v2base.keys, sealed: email: _vf & {recipients: ["test-d@1", "test-e@1"]}}
_v2pk1: {keys: _v2base.keys, sealed: email: _vf & {recipients: ["test-a@1"]}}
_v2next: {keys: _v2base.keys, sealed: email: _vf & {recipients: ["test-d@1"], next: ["test-e@1"], opens: ["test-a@1"]}}

cases: "vault pv2: pv2 is the spec's default; a pk1 recipient is an error unless minFormat is pv1; pk1 keys stay open-only": {
	suite: "vault"
	steps: [
		{call: "vaultpv2.emitRefusesChecked", args: [_v2spec], expect: false, why: "pk2 recipients, a pk1 key only listed in keys"},
		{call: "vaultpv2.emitRefusesChecked", args: [_v2spec & {minFormat: "pv2"}], expect: false},
		{call: "vaultpv2.emitRefusesChecked", args: [_v2pk1], expect: true, why: "a pk1 recipient, by default"},
		{call: "vaultpv2.emitRefusesChecked", args: [_v2pk1 & {minFormat: "pv2"}], expect: true},
		{call: "vaultpv2.emitRefusesChecked", args: [_v2pk1 & {minFormat: "pv1"}], expect: false, why: "the explicit legacy escape"},
		{call: "vaultpv2.emitRefusesChecked", args: [_v2pk1 & {minFormat: "pv3"}], expect: true, why: "a format that does not exist"},
		{call: "vaultpv2.emitRefusesChecked", args: [{keys: _v2base.keys, sealed: email: _vf & {recipients: ["test-d@1"], opens: ["test-a@1"]}}], expect: false, why: "a pk1 key only in opens"},
		{call: "vaultpv2.emitRefusesChecked", args: [{minFormat: "pv1", keys: _v2base.keys, sealed: email: _vf & {recipients: ["test-d@1", "test-a@1"]}}], expect: true, why: "mixed formats in one field, even with the legacy escape"},
		{call: "vaultpv2.emitRefusesChecked", args: [{minFormat: "pv1", keys: _v2base.keys, sealed: email: _vf & {recipients: ["test-a@1", "test-d@1"]}}], expect: true},
		{call: "vaultpv2.emitRefusesChecked", args: [_v2spec & {experimental: pv2: true}], expect: true, why: "the experimental switch is gone: the definition is closed"},
		{call: "vaultpv2.emitRefusesChecked", args: [_v2spec & {experimental: pv2: false}], expect: true},
		{call: "vaultpv2.emitRefusesChecked", args: [_v2spec & {keys: "test-x@1": publicKey: "pk2.AAAA"}], expect: true, why: "a pk2 key of the wrong length"},
		{call: "vaultpv2.emitRefusesChecked", args: [{keys: "test-a@1": publicKey: "pk1.p7o7E2M5LPZ38MsLkHdJ2x7BcWhK4SpJiSx6FBJZASw", sealed: {}}], expect: false, why: "keys alone need no format"},
	]
}

cases: "vault pv2: next and opens are held to the app's keys, to the newest format and apart from the recipients": {
	suite: "vault"
	steps: [
		{call: "vaultpv2.emitRefusesChecked", args: [_v2next], expect: false, why: "recipients d, next e, opens a"},
		{call: "vaultpv2.emitRefusesChecked", args: [{minFormat: "pv1", keys: _v2base.keys, sealed: email: _vf & {recipients: ["test-a@1"], next: ["test-d@1"]}}], expect: false, why: "a pv1 field moving to pv2"},
		{call: "vaultpv2.emitRefusesChecked", args: [{keys: _v2base.keys, sealed: email: _vf & {recipients: ["test-d@1"], next: ["test-a@1"]}}], expect: true, why: "next is a pk1 key"},
		{call: "vaultpv2.emitRefusesChecked", args: [{keys: _v2base.keys, sealed: email: _vf & {recipients: ["test-d@1"], next: ["test-z@1"]}}], expect: true, why: "next is not a key of the app"},
		{call: "vaultpv2.emitRefusesChecked", args: [{keys: _v2base.keys, sealed: email: _vf & {recipients: ["test-d@1"], next: ["test-d@1"]}}], expect: true, why: "next overlaps the recipients"},
		{call: "vaultpv2.emitRefusesChecked", args: [{keys: _v2base.keys, sealed: email: _vf & {recipients: ["test-d@1"], next: ["test-e@1", "test-e@1"]}}], expect: true, why: "next repeats a kid"},
		{call: "vaultpv2.emitRefusesChecked", args: [{keys: _v2base.keys, sealed: email: _vf & {recipients: ["test-d@1"], opens: ["test-z@1"]}}], expect: true, why: "opens is not a key of the app"},
		{call: "vaultpv2.emitRefusesChecked", args: [{keys: _v2base.keys, sealed: email: _vf & {recipients: ["test-d@1"], opens: ["test-d@1"]}}], expect: true, why: "opens overlaps the recipients"},
		{call: "vaultpv2.emitRefusesChecked", args: [{keys: _v2base.keys, sealed: email: _vf & {recipients: ["test-d@1"], next: "test-e@1"}}], expect: true, why: "next is a list"},
	]
}

cases: "vault pv2: the emitted spec carries minFormat, next and opens, and says pv2 when the spec left it out": {
	suite: "vault"
	steps: [
		{call: "vaultpv2.emitText", args: [_v2next]},
		{keep: "js"},
		{use: "js", matches: "\"minFormat\": \"pv2\""},
		{use: "js", matches: "\"next\": \\[\\s*\"test-e@1\"\\s*\\]"},
		{use: "js", matches: "\"opens\": \\[\\s*\"test-a@1\"\\s*\\]"},
		{call: "vaultpv2.emitText", args: [_v2pk1 & {minFormat: "pv1"}], matches: "\"minFormat\": \"pv1\""},
	]
}

// pv1 is open-only (PRONTO-3869): sealing to a pk1 key needs the legacy escape; opening never does.
cases: "vault pv2: seal to a pk1 key is refused without legacy pv1, and works with it": {
	suite: "vault"
	steps: [
		{call: "vaultpv2.sealOpt", args: [["a"], _vctx, _vmsg, "none"], throws: "pv1 is open-only"},
		{call: "vaultpv2.sealOpt", args: [["a", "b"], _vctx, _vmsg, "none"], throws: "pv1 is open-only"},
		{call: "vaultpv2.sealOpt", args: [["a"], _vctx, _vmsg, "pv2"], throws: "invalid legacy", why: "the option names the format it allows"},
		{call: "vaultpv2.sealOpt", args: [["d"], _vctx, _vmsg, "none"], matches: "^pv2\\.", why: "pk2 needs no option"},
		{call: "vaultpv2.sealOpt", args: [["d"], _vctx, _vmsg, "pv1"], matches: "^pv2\\.", why: "and the option changes nothing for it"},
		{call: "vaultpv2.sealOpt", args: [["a"], _vctx, _vmsg, "pv1"], matches: "^pv1\\."},
		{keep: "s"},
		{call: "vaultpv2.openText", args: ["a", _vctx, "$s"], expect: _vmsg, why: "open takes no option"},
	]
}

cases: "vault pv2: rewrap pv1 to pv2 needs no legacy; to pv1 it does; pv2 to pv1 is refused either way": {
	suite: "vault"
	steps: [
		{call: "vaultpv2.sealOpt", args: [["a"], _vctx, _vmsg, "pv1"]},
		{keep: "s1"},
		{call: "vaultpv2.rewrapOpt", args: ["a", _vctx, "$s1", ["d"], "none"], matches: "^pv2\\."},
		{keep: "up"},
		{call: "vaultpv2.openText", args: ["d", _vctx, "$up"], expect: _vmsg, why: "the plaintext is unchanged"},
		{call: "vaultpv2.sameData", args: ["$s1", "$up"], expect: true},
		{call: "vaultpv2.rewrapOpt", args: ["a", _vctx, "$s1", ["b"], "none"], throws: "pv1 is open-only", why: "pv1 to pv1 without legacy"},
		{call: "vaultpv2.rewrapOpt", args: ["a", _vctx, "$s1", ["b"], "pv1"], matches: "^pv1\\.", why: "with legacy"},
		{call: "vaultpv2.rewrapOpt", args: ["d", _vctx, "$up", ["a"], "none"], throws: "pv1 is open-only"},
		{call: "vaultpv2.rewrapOpt", args: ["d", _vctx, "$up", ["a"], "pv1"], throws: _vopenFail, why: "never back to pv1, not even with legacy"},
	]
}

cases: "vault pv2: generateKeyPair makes a pv2 pair unless asked for pv1": {
	suite: "vault"
	steps: [
		{call: "vaultpv2.newPair", args: ["test-n@1", "default"], expect: {pk: "pk2.", sk: "sk2.", pkLen: 1626, skLen: 47}},
		{call: "vaultpv2.newPair", args: ["test-n@1", "pv2"], expect: {pk: "pk2.", sk: "sk2.", pkLen: 1626, skLen: 47}},
		{call: "vaultpv2.newPair", args: ["test-n@1", "pv1"], expect: {pk: "pk1.", sk: "sk1.", pkLen: 47, skLen: 47}},
	]
}

// A pv1 value sealed once on a TEST-ONLY key and committed: pv1 keeps opening (a format regression check).
cases: "vault pv2: a fixed pv1 value still opens": {
	suite: "vault"
	steps: [
		{call: "vaultpv2.openWith", args: ["test-g@1", "sk1.frNa2iQvQGnd7g7jgpw5DcakMULDqC-4lMGAsDadTmg", {app: "bonk", table: "profiles", column: "email", row: "r1", owner: "u1"}, "pv1.1.test-g@1.gHORK_M27z4WhuTgb6sbKTUqZ1p1C_dICW_QEwpqCno.F7iEfg3zZMwWKyhaGjEH5oFQkZNoZv_ic40kmona0H0agLocUkK6ONuxiHgHqYhj.KTLvKvrvkbAxmvV1.3Ql3z5QIKszbbCEFLtUJ6_WHiTLY2Uv4Odc3XgjwhA"], expect: "ana@example.com"},
		{call: "vaultpv2.openWith", args: ["test-g@1", "sk1.frNa2iQvQGnd7g7jgpw5DcakMULDqC-4lMGAsDadTmg", {app: "bonk", table: "profiles", column: "email", row: "r2", owner: "u1"}, "pv1.1.test-g@1.gHORK_M27z4WhuTgb6sbKTUqZ1p1C_dICW_QEwpqCno.F7iEfg3zZMwWKyhaGjEH5oFQkZNoZv_ic40kmona0H0agLocUkK6ONuxiHgHqYhj.KTLvKvrvkbAxmvV1.3Ql3z5QIKszbbCEFLtUJ6_WHiTLY2Uv4Odc3XgjwhA"], throws: _vopenFail, why: "bound to its row"},
	]
}

cases: "vault pv2: a fixed pv2 value is committed as a format regression check": {
	suite: "vault"
	steps: [
		{call: "vaultpv2.openText", args: ["d", {app: "bonk", table: "profiles", column: "email", row: "r1", owner: "u1"}, "pv2.1.test-d@1.P0LereGo8SXgt_o_u-34bk4N8jYotf5A6VAVZqXgajLLucgp8wla-duYH_EzDS_AbGbhUEfH4-81QJjo8Jtgl3_ll9gxE3lbF6GRnnfXOvm6UedBOo8hq_IQWnx9iDid4mAVjRDf3t3VNtgbem31bBo82jSdpmI42h9WOmBzx8vJ02rT_OElhrU-Stvt5n9ias9zNmBhd_bKG3yMS5ouzlLuUrOGCYR8g9Vi3Cc6nwcbqMLk3CWkbLdSSYVe6mrEK-ORR2WBeWMfJs7FJn_mc9mqUoHn2YNTZKlgDwEeLRzZdCLfXlGKOpM6rzYcV-eIDK9-A6t0I5cd50ltYhDBSjTkROzVYmeG3mzMkdJ_nl6Na-JYe2t8LV4F00ofq7gn85PHt0DiDCJQ9sgymBkKJyEoC6x9KY9pnXQ3qCWFiQSrpZ8xzsg82GrHuiCCiqKaE5970_ZobzYpR-IqneoBUuyVSY34Szhog2gUKOgsy3yv4XvbkQascrWjDSrHNSRWq75iLcIYoJbU9rGNSuWCZNQmgtvYdkg3CnePluIvSiwJa4HZKW14ARJ1LnZeXqmBiF_FJYXvofh8oBkkucXVOE_qtacbpjAKDFfWtu4nEI2bOAqpbkJv2Xsh7q2mv51s5bX-9atbPSQPBgmtNEK_62HFpsl-6mxw-XoVrUuH4zcHG3Ywpr-zWr0IkeTtGfwkluF_opTzmDmzKMlIkJ4jvgGpBq1q5Jvqf4C7MtNKyNWyNuEvwkBpXeBK39rduu6kscCmlaEZXgj2scBDbLh7KjdGOI_97Kk-2Ss-XBmPBQijYjEyoLAeJTHb15z5tgVgBZgzyIUexMiwKnxGcy_lgsYEza-6MG2Ti_ZIwwVjqwwEDYOrWPjCcVCj0GV4Q8IGAV8VCLm6wRjHxNtbcMPYAQwug9ZeDpSfjFqOqk5Dva4SkgM1SOv3QYPCwjiYDLKqDXvSgARa1iGzh9iDNK4f29Qlw88_H4M66oj9Gi-Cf_VkykOeLK9yAznnPsoGcCxaUErznUFXxrNimfs8pM0B3UAZObJKRkMgXbUyXPo97K35c4j2-gOhdmMkpnMB32Rz-Ya7SjfkbEo33lSO_ZXsSjX-UIq0l_G2ZmSQy9-gBZ3Hkd94IBYIu_nHMEqSJR0FJG_TlApAg1iAeKFmv3WvonTWcNmJ5O21-jJgawunFtkbdPKPe1qX8PTTJUlCtjyYsuAZ-BD3f7XZ46_YZovK9qYULAu59MfBj3JOu96eufdDXRv4M6bZSqiyq5lodaM7GI6AZblQc7kyEL7izldekTyFZiSyzh7D5-65OF3gRtyL2DmqH4_kYq7x4gVsKYKctb5z2V0szMlpEiXT4HAOa9Ez7RboQxmNymX8rfoUV1Z5q2Q_5wRgAdnqA1tL7ayy5DxdGQOCSPlohadYW9OVdvf6HVpSN0IMO_PZ5BcGOBtbfxght22zvMyGxrRMI8tDXw3RybWeDAaJyEX11fuQcQ.SPUZG1csfs2Ahb_Jh8wea-ZCY-C3Wyujbou9KdU9rrcBYeHj-l-iIwYk5BHWpukQ.odKuj7dcbOnj96EX.A5buD0RxXqIf7SyVBD-MPHMz2SX74ykDIE7dbUtnH5igtXkv"], expect: "pv2 regression value"},
		{call: "vaultpv2.openText", args: ["d", {app: "bonk", table: "profiles", column: "email", row: "r2", owner: "u1"}, "pv2.1.test-d@1.P0LereGo8SXgt_o_u-34bk4N8jYotf5A6VAVZqXgajLLucgp8wla-duYH_EzDS_AbGbhUEfH4-81QJjo8Jtgl3_ll9gxE3lbF6GRnnfXOvm6UedBOo8hq_IQWnx9iDid4mAVjRDf3t3VNtgbem31bBo82jSdpmI42h9WOmBzx8vJ02rT_OElhrU-Stvt5n9ias9zNmBhd_bKG3yMS5ouzlLuUrOGCYR8g9Vi3Cc6nwcbqMLk3CWkbLdSSYVe6mrEK-ORR2WBeWMfJs7FJn_mc9mqUoHn2YNTZKlgDwEeLRzZdCLfXlGKOpM6rzYcV-eIDK9-A6t0I5cd50ltYhDBSjTkROzVYmeG3mzMkdJ_nl6Na-JYe2t8LV4F00ofq7gn85PHt0DiDCJQ9sgymBkKJyEoC6x9KY9pnXQ3qCWFiQSrpZ8xzsg82GrHuiCCiqKaE5970_ZobzYpR-IqneoBUuyVSY34Szhog2gUKOgsy3yv4XvbkQascrWjDSrHNSRWq75iLcIYoJbU9rGNSuWCZNQmgtvYdkg3CnePluIvSiwJa4HZKW14ARJ1LnZeXqmBiF_FJYXvofh8oBkkucXVOE_qtacbpjAKDFfWtu4nEI2bOAqpbkJv2Xsh7q2mv51s5bX-9atbPSQPBgmtNEK_62HFpsl-6mxw-XoVrUuH4zcHG3Ywpr-zWr0IkeTtGfwkluF_opTzmDmzKMlIkJ4jvgGpBq1q5Jvqf4C7MtNKyNWyNuEvwkBpXeBK39rduu6kscCmlaEZXgj2scBDbLh7KjdGOI_97Kk-2Ss-XBmPBQijYjEyoLAeJTHb15z5tgVgBZgzyIUexMiwKnxGcy_lgsYEza-6MG2Ti_ZIwwVjqwwEDYOrWPjCcVCj0GV4Q8IGAV8VCLm6wRjHxNtbcMPYAQwug9ZeDpSfjFqOqk5Dva4SkgM1SOv3QYPCwjiYDLKqDXvSgARa1iGzh9iDNK4f29Qlw88_H4M66oj9Gi-Cf_VkykOeLK9yAznnPsoGcCxaUErznUFXxrNimfs8pM0B3UAZObJKRkMgXbUyXPo97K35c4j2-gOhdmMkpnMB32Rz-Ya7SjfkbEo33lSO_ZXsSjX-UIq0l_G2ZmSQy9-gBZ3Hkd94IBYIu_nHMEqSJR0FJG_TlApAg1iAeKFmv3WvonTWcNmJ5O21-jJgawunFtkbdPKPe1qX8PTTJUlCtjyYsuAZ-BD3f7XZ46_YZovK9qYULAu59MfBj3JOu96eufdDXRv4M6bZSqiyq5lodaM7GI6AZblQc7kyEL7izldekTyFZiSyzh7D5-65OF3gRtyL2DmqH4_kYq7x4gVsKYKctb5z2V0szMlpEiXT4HAOa9Ez7RboQxmNymX8rfoUV1Z5q2Q_5wRgAdnqA1tL7ayy5DxdGQOCSPlohadYW9OVdvf6HVpSN0IMO_PZ5BcGOBtbfxght22zvMyGxrRMI8tDXw3RybWeDAaJyEX11fuQcQ.SPUZG1csfs2Ahb_Jh8wea-ZCY-C3Wyujbou9KdU9rrcBYeHj-l-iIwYk5BHWpukQ.odKuj7dcbOnj96EX.A5buD0RxXqIf7SyVBD-MPHMz2SX74ykDIE7dbUtnH5igtXkv"], throws: _vopenFail},
	]
}
