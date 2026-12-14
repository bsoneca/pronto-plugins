// What the pv2 cases call (vault/vault.ts, the X-Wing format, the default): pv2 on three fixed TEST-ONLY X-Wing keys d, e and f,
// generated once for these cases: they protect nothing and appear nowhere else. Keys a, b and c (vault.js) are pv1.
import { b64, generateKeyPair, kidsOf, open, rewrap, seal, suiteIds } from "../../vault/vault.ts";
import { emitChecked } from "../../vault/emit.ts";
import { XWing } from "npm:@hpke/hybridkem-x-wing@0.7.1";
import { Aes256Gcm, CipherSuite, HkdfSha256 } from "npm:@hpke/core@1.10.1";
// Test only: the vector's AEAD (ChaCha20-Poly1305), to run the whole key schedule against it. Not imported by vault.ts.
import { Chacha20Poly1305 } from "npm:@hpke/chacha20poly1305@1.8.1";
import { TEST_ONLY_KEYS as PV1 } from "./vault.js";

const PV2 = {
  d: { kid: "test-d@1", publicKey: "pk2.T1W4nSjMF9cwFdRB3bK4zQMMSEOXFXqTT9tHVWcD53QTN7NncCs6VUEg7CPJz2WdsXEn5CdSpTeyI6e0utGWK9kbA-wX0BIbLaka3aezq5k4dKgDUkTJfXZkLfh6kuuV5mUQebxu3goKpPpj78R-Nxk9a4BxnoM6IHU1tUeL4eIwqBJnXcUUfOam1UPB3eK__5kJRRc6qJlqanhSRScfLcBWIsFwNIjDjJrJ8ASWAyUf82h8weghZKeHp_VfMLC_wPyAlJFl1DMgCQaufHe0IpR2XZrMgSXExZl3RFshtqwMALmDFBeODycNJ0dFi3gQHhZeVFM4rsGlXiXKnlgO9_I3SqqxUYZs_QyFL-SCe9ioJbFEjenKcoXLfYlfr7ZvnHBMhAOfQOiJ3Yiwb_BeA1WPYQwWR4WlXHYLwEQ8K1GeAQDDw0Br-8BI_mBvrrZMssYNMbpnb_lU45jBVUl_i2KtlugzsBce-HULvAOk0IJf1MpfMQsf8dl-KtZvLeG8s7GfRfxYZHYQiBECtikPjdORCRJ4nJgH7ZsaD3xLW5evWssoF0B8FSlDsPdGuRKqkPpU3Ken-rimkAett-ltCURwybaIRttQcrWHzdoYOOY0TbRFw5YoPxaaNYWHTGCHCuoGW5SqXMq-s_Yp9iNwk4kkniLOuOtGYKp0ZwicJBcqY1CZYdkMR5YTYQWdNyNr1EAu2pioLeykz8qPD1ZcinF1ulGRijw8ViNX5pC4y9p5IXuiEhIcU8GMIqM0KnuQ8fd3GGBZQclFNUuf0_Kd_aRI0PVadnrK04nJA2SrWPhtmLPBPepjrzc370M_O7U4j9x6TaWk0ZxVQuvBQyY2m7icb8nI_ZKfIawAz5PMHcoPSNw-MmShdBW_fURKc-RYh7hQ_vdKbJo4TKIOcTTNhjRXvkBpqcjD85Roc7aff7dV0wCzWEAmqiHEaxm2c_EtjQZYLEKYwZddp-y0koiVejHFz-oXgiaAh7lbnvYThVQ7P2AwkRxX1WVN4gu2r9GV40UrfzvEHZeo0shTCmOF5IGrB9tVkKxnttktGcAw0JpOTdCgdDiorjhoy7FlLqcYXjtrSxm6-Vof6ZSwiNiLMoI_-Tw-quxsxRu06pRjOoOBUDhMVAefSgVJf9UJJEcqLkhlIqSPyNGVQOQPALpQq1gen6KZKoeXzGyDkeG96PTPhoKhqrDPXpge_eaT5ooZnqAL6MlFg6ACM7yicTx4CLsMZ4DP-ElTkgcDlSXISXhk16x4OhIzdqC1gGgmm2GvEFkd8zucqnBqs6jHAiwFW-cvUoCA0KQIQIsipRJjLurC3lCJMWKH58qf0jwRA1ccF6ItEJMXMZKgOPOT9qdDnckBU-zK2ZqofNXK-KhisJSp3Nt1n3uYOPwNeYo-GQVXeWcNC2oz5JmkPvwvqpiWjHSDOWF2H5JgoMGJCyelxqNdESfFv8uH8ZZF4zUiiHlGLJwbhIVjc6m6_KNH38TPNPuc5HsBxvdzWdw2DhS_V-U4QeM--GklwrCt2aNA-0SBcRo35EQLhwkXiWnoQo0FIWaAxTIVGHQTEoa7n7UMMChpV1n-depNSNzhD7RowxwxBT_7q6bvgJfEGA-Z9cfhPw", privateKey: "sk2.aD55T6kZEANoIzsBFU3vsRQF-LcEaHBrG_5JPnWXxlU" },
  e: { kid: "test-e@1", publicKey: "pk2.8sCB07oNewA4m3QhbKCKPfQVUvQ0UgwLLgBR2duEPJS8yOh1mOGpDjLC9BcRgpIGlBlnQWlQtSJBt_aiO3mTO-SL4Blx6oRkMVuz0elyTvapkOUt8mkngVlSdbIU9sxkgLMHUud8U9NadgtZy0lA2cSZfggOfdeW_ohGvUPBG5Mr75G_U1y1tad9zkjAU5ozNgdLW6g35rUg3uAC-1l7BImw3yzHQ_tSVOii7sCUBMcQtcxAjEqbMDeGu9PCfhG4vIlI_-xf5yAXhZps7LkViYChinq94nmpnqMEpPCn1BVZMkMlqqDAchGrwAlNhkE9imhJqKSzD1p6oyt0QnR5TQyY0yi9bceQtgCG3tS2Dqqv8qFG7xwR1uk_QGWUosfPv8duXLKytXQM3tMsPBQOp_UTxskJIVYMLcfE6BkrdfqaDBCo-hNJzowh6As-WmxjHgqDOTmG2Spny3GXyflgPOSRS7c7zClGdYRiVELJuoWTxImh9rhewBsW8jhFQfNvovSyWzYY5glyYWx4wosG8PZEw8WawHFUntIJ0tyx0Qo9psdLLfgDF4Jzm2mb17xgOQkbS0dVvCYHtIOykIe0PiW2_HeI0OeQXgGTl7JfCEGSeDcaeBS6bEJWtBDKYiEDSeVEOJQtBucvcgNZjiwj-5jMyvtrasbO6TQ_xVhWYJA0XOMFWIWgilJdskds-2qTMiGahQEFiSSdIXkSRROpUcYrsHA9RwoWgyVfoUFrYXUpCrRr8UtNTtVuDNyXOkoyHjA7WYgky2OVRFC2yJV1vhgWWXmdHFzGg1N8V-fBtXpCVvQPeNs0pKCUAjh_c1SqF5GOdFYTRVCgHEpL8hatmVI1dEh2DxUjoPa2CiFgzmFBiwl61tJWELJgrWJrHyxjBTCLgSnDDWNtKoO-srpyPDViu2OkX2CKuaBB1pSTDSENuweE1cSNp4UdvUFTNkLGUeOaifrMkwAzQQhCAAucjHDMtTTECAiA2wBF_sW54JIzDEeztouHAeBG96Y6q4Me41t0smHJTvdXQqSqGsm9-xBaH1EOaFFSRyZuqQBktPMdN4ALpKlWRxtLNwS-ngOgEZWc-5gWDHA8H_jMGlWjyAOKX8eTVHBF1xUSdTklocmoUJceeuNK6gehKDmP_zAU3-tU3oxEAdBNJ7BmWmqWmkurAaNAtbgFarHIQXLC0Yc4KUiMqrsNqwfC4-x3xGZh0xGx6FuS3yjINgge_AZI4Gc_NGQUbyVHbOMOlix_kMQvfNKCK8VtfzSrBdUkCMKdglWxG0GX24BmZpEpYvUl4UkThGmBWPi6okRAnUxd3mLHopg4FHIyNvJKbkpsAYLAXRvP_lMMNDKA0tkJgQKwoMpuMPdKiqJmkAaHGqsErVQKurRktpg7u_yIIrihMFe0yyRrqktl0-SZ1SJjkstvfTV7V-ECeBYW0TmDRHlioQJVxsaHMxaLiqOL0Ws0XsIDlAO-ggCYu8aFb0rH6dQIJ2UpQqSpGCQdRHqmwWZAg_UFc4p-QMkQ0AMPYOC-ZjApDR9t53rp-cWrC0vMi6HpsCAdxb2zwYPh7WlXcVJlBBu9Q5gygMcFeWPFHmqvVF_3LkxtOqgYCNmMy6IkLXNhEg", privateKey: "sk2.HuJQNyc8QgAjLHIjhWHtKbyKDZi7u8dYIY8IAHMtMjM" },
  f: { kid: "test-f@1", publicKey: "pk2.xSuQe4CPqlxyWxGkJBbCZFQrHnx4mHkXjFtIuchFe-cRBCoMw6Coc7MMH4Yg6ewImATD4-zP1PwNw_oRSKjFXLNIRoum7IQJLQAKStRNuPCKj0CCbCoxoIanvzV5GZG-zQFGBdVsWtiClchzrgVlf6tLVuxl68GhHhwb0Xtc-gO6kExm8Ip76NlltmKwlEp4anNuXOGi4Py-AUvLxzJFvwQCi5zAZ1aqIcGK9WySm-gosWxDPmQfnuZAdei3T0TBpfO6eidQPSuzpqcXIjMP_mhrXEGmv3TB2iVXwBPGBEd-ADYcFwgK0zsP67Q4zxy7RjlZA6V24JpDSWi_akupsTFml0K_W-xfY6dWDdSSiRDDzDKBCKSxzFU3nOKBE1CobLFN8IYIG7rP6UmDlJx-XEOp4sNF4Bpf3FRblgFWkiCtGUgdAlQ39eBQcUt-LFM0VKeq2bKq7jGcsfJ0Fyqmxuag4MaoyYoKVlYAnguugoG5_UmSeHcsablvKmEHpIi4pde4yewKxotp7RFYy5E_qaOdN9RGphuIwnEDgxx11utF50XCwSYRvzLDqYY6AZwAAPeU0HYRmBHJHNITcje-HutlGuwpK_R34XpiGNWFnFN9NjcertIsFwGq7SSwEgxJfEJi73x0oaOVgrdp5oN9Wem2l5puV3Ybsgd6qoICfMyZKNhiCIuOwkFwT9uO1XUo8XJQRwVBo2PMrMOzDSq_V_IUUbURs-SKnwsOwvHOE_MoDpWzBjcMrTc9DEZ35ayjjJQ97Oq30FpNBrEVxvQK_Dpd7BnNHvCBmECFwnuMKEUnQHetdcdZUWKNs8VHC7sCUQgWScTJsbYyDTULpjIxgNlK7Eo-FRdSOia8jteN2AV4wysxdxYE8DFB-ObNRZRVFhR-AbMIFcI0pGIpUOu_6kSyHxtIgHKm3nNMgBQvhDhWr8AHF9gTdxEqduSiBYG4LashpJq4UYOfZWuaD-W3EPaOXDEkDSU7Kiuj4POLYpVLB7Zd_9pqtMG6EPkd0horrTAf2yu66bcKpFU4gPyh-Oi9RbSF7EyE7CM6v0dx0GR7apcXaLZf0nvKBzpD1sAN0djLwpJ5wJSQNfZXF1egVEapnIcC2nx5wBqstsxnxtwR2px9ukG62kRJ3_IO2wdQY2oU1dAfJ0JJUfB90yYjI6KJLkIRoCImjfMuWGkzM4AetkAFbWsEN1wYeUuCD1Ms9MJlpxm6C9kAG1UPBZuMjWp0KHFBPGQmrftMqlMdtLxRzOdjkKs461W0e9o3xFHHykQSWcvLUlEi_MpiU0dUBdl-oeeLMalkaUc4QvhDuBkVOvB5hzd30rI1nHt2TYS2AbBvmIlh04oPsrqs_luzT6CmUSdxm-qNWaCDnIuUNuRl96wLMmO9oxo3TrKfyYIe9ek5x-e1ajSxjoxwJ6EYxPuE-jZrcMxF68M6WwlmICMvODy1LTBN91mvvwrGCwRol-UG44mjdsY9r1Nnsihd1GSbsESXkfONXcGR1EXMDJwcQBhJJjSi0ewDAFa01VR3j_X5QDRodiNZSNeISdc54gxkYhDQvw_Tb6ppzTwrpZNx0u9hWfHPhrNIEO9hr_ot023DQd7i0QXYpZPOkmjsWA", privateKey: "sk2.I7xwEeNQRkkLLC9W-O5g3_8sNRK6VTS94VIEoboDNBw" },
};
const ALL = { ...PV1, ...PV2 };
const pub = (n) => ({ kid: ALL[n].kid, publicKey: ALL[n].publicKey });
const priv = (n) => ({ kid: ALL[n].kid, privateKey: ALL[n].privateKey });
const dec = (u8) => new TextDecoder().decode(u8);

// The pv1 keys (a, b, c) are open-only: where a case seals or rewraps to one it passes the legacy escape, which pk2 keys ignore.
export const sealTo = (names, context, plaintext) => seal({ recipients: names.map(pub), context, plaintext, legacy: "pv1" });
export const sealBytes = (names, context, ints) => seal({ recipients: names.map(pub), context, plaintext: Uint8Array.from(ints), legacy: "pv1" });
export const openText = async (n, context, sealed) => dec(await open({ key: priv(n), context, sealed }));
export const openBytes = async (n, context, sealed) => Array.from(await open({ key: priv(n), context, sealed }));
export const rewrapTo = (n, context, sealed, names) => rewrap({ key: priv(n), context, sealed, recipients: names.map(pub), legacy: "pv1" });
export const kids = (sealed) => kidsOf(sealed);
export const sameData = (a, b) => a.split(".").slice(-2).join(".") === b.split(".").slice(-2).join(".");
export const format = (sealed) => sealed.split(".")[0];
export const length = (sealed) => sealed.length;

// The parts of a sealed value, by position: `pv2.<n>.(<kid>.<enc>.<wrapped>)*.<iv>.<ct>`.
const B = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
export const flip = (sealed, part) => {
  const f = sealed.split(".");
  const n = Number(f[1]);
  const i = { enc: 3, wrapped: 4, iv: 2 + 3 * n, ct: 3 + 3 * n }[part];
  f[i] = B[(B.indexOf(f[i][0]) + 16) % 64] + f[i].slice(1);
  return f.join(".");
};
const entries = (sealed) => { const f = sealed.split("."); return { f, e: [f.slice(2, 5), f.slice(5, 8)], tail: f.slice(8) }; };
export const strip = (sealed, kidIndex) => { const { f, e, tail } = entries(sealed); return [f[0], "1", ...e[1 - kidIndex], ...tail].join("."); };
export const reorder = (sealed) => { const { f, e, tail } = entries(sealed); return [f[0], "2", ...e[1], ...e[0], ...tail].join("."); };
export const reprefix = (sealed, from, to) => to + sealed.slice(from.length);
// A pv2 value opened as if it were pv1, and the reverse: refused, whichever way the prefix is changed.
export const openWithOtherKey = (keyName, context, sealed) => open({ key: priv(keyName), context, sealed });
export const sealMixed = (names, context) => seal({ recipients: names.map(pub), context, plaintext: "x", legacy: "pv1" });
export const sealWithPrivate = (n, context) => seal({ recipients: [{ kid: ALL[n].kid, publicKey: ALL[n].privateKey }], context, plaintext: "x" });
export const emitRefusesChecked = async (spec) => { try { await emitChecked(spec); return false; } catch { return true; } };
export const publicKeyOf = (n) => ALL[n].publicKey;

// The X-Wing KEM against draft-ietf-hpke-pq's 0x647a vector, and the whole suite
// (X-Wing, HKDF-SHA256, AES-256-GCM) on that vector's key: the vector covers the KEM only.
const hexBytes = (h) => Uint8Array.from(h.match(/../g).map((b) => parseInt(b, 16)));
const toHex = (buf) => [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, "0")).join("");
export const xwingKat = async (v) => {
  const kem = new XWing();
  const kp = await kem.generateKeyPairDerand(hexBytes(v.skRm));
  const pk = toHex(await kem.serializePublicKey(kp.publicKey)) === v.pkRm;
  const ss = toHex(await kem.decap({ recipientKey: kp.privateKey, enc: hexBytes(v.enc).buffer })) === v.shared_secret;
  return { pk, ss };
};
export const xwingSuite = async (v) => {
  const suite = new CipherSuite({ kem: new XWing(), kdf: new HkdfSha256(), aead: new Aes256Gcm() });
  const kp = await suite.kem.generateKeyPairDerand(hexBytes(v.skRm));
  const msg = new TextEncoder().encode("whole suite");
  const { enc, ct } = await suite.seal({ recipientPublicKey: kp.publicKey, info: new TextEncoder().encode("pv2|kat") }, msg, new TextEncoder().encode("aad"));
  const back = await suite.open({ recipientKey: kp.privateKey, enc, info: new TextEncoder().encode("pv2|kat") }, ct, new TextEncoder().encode("aad"));
  // And the vault's own pv2 on the vector's key.
  const ctx = { app: "bonk", table: "t", column: "c", row: "r", owner: "o" };
  const sealed = await seal({ recipients: [{ kid: "test-k@1", publicKey: "pk2." + b64(hexBytes(v.pkRm)) }], context: ctx, plaintext: "whole suite" });
  const opened = new TextDecoder().decode(await open({ key: { kid: "test-k@1", privateKey: "sk2." + b64(hexBytes(v.skRm)) }, context: ctx, sealed }));
  return { suite: new TextDecoder().decode(back), vault: opened, sealedFormat: sealed.split(".")[0] };
};

// The suite pv2 ships, by its ids.
export const productionSuite = () => suiteIds("pv2");
// The whole HPKE key schedule against the vector (KEM 0x647a, KDF 1, AEAD 3), which is the draft's only suite on this KEM: the
// recipient context from `enc` must open the vector's first encryption (so its key and base_nonce are the vector's) and give
// its first export. A wrong KEM id in the suite id or a wrong KDF label would fail here. pv2 itself wraps with AES-256-GCM (AEAD 2).
export const xwingVector = async (v) => {
  const suite = new CipherSuite({ kem: new XWing(), kdf: new HkdfSha256(), aead: new Chacha20Poly1305() });
  const kp = await suite.kem.generateKeyPairDerand(hexBytes(v.skRm));
  const ctx = await suite.createRecipientContext({ recipientKey: kp.privateKey, enc: hexBytes(v.enc).buffer, info: hexBytes(v.info) });
  const e = v.encryptions[0];
  const pt = toHex(await ctx.open(hexBytes(e.ct).buffer, hexBytes(e.aad).buffer));
  const x = v.exports[0];
  const exported = toHex(await ctx.export(hexBytes(x.exporter_context).buffer, x.L));
  return { ids: [suite.kem.id, suite.kdf.id, suite.aead.id], opens: pt === e.pt, exports: exported === x.exported_value };
};

// The legacy option as a case sets it: "none" passes no option at all.
const lg = (l) => (l === "none" ? undefined : l);
export const sealOpt = (names, context, plaintext, legacy) => seal({ recipients: names.map(pub), context, plaintext, legacy: lg(legacy) });
export const rewrapOpt = (n, context, sealed, names, legacy) => rewrap({ key: priv(n), context, sealed, recipients: names.map(pub), legacy: lg(legacy) });
// A key pair as generateKeyPair makes it: its prefixes and lengths, never the key.
export const newPair = async (kid, format) => {
  const p = format === "default" ? await generateKeyPair(kid) : await generateKeyPair(kid, format);
  return { pk: p.publicKey.slice(0, 4), sk: p.privateKey.slice(0, 4), pkLen: p.publicKey.length, skLen: p.privateKey.length };
};
// A value opened with a key given in the case (a committed TEST-ONLY pair).
export const openWith = async (kid, sk, context, sealed) => dec(await open({ key: { kid, privateKey: sk }, context, sealed }));
export const emitText = (spec) => emitChecked(spec);

// One vector of draft-connolly-cfrg-xwing-kem: the public key from the seed, the ciphertext and shared secret of an encapsulation
// run with the vector's eseed (the library's deterministic entry point is the `ekm` of encap), and the shared secret of decapsulating the ciphertext.
export const xwingDraft = async (v) => {
  const kem = new XWing();
  const kp = await kem.generateKeyPairDerand(hexBytes(v.seed));
  const e = await kem.encap({ recipientPublicKey: kp.publicKey, ekm: hexBytes(v.eseed) });
  return {
    pk: toHex(await kem.serializePublicKey(kp.publicKey)) === v.pk,
    encapCt: toHex(e.enc) === v.ct,
    encapSs: toHex(e.sharedSecret) === v.ss,
    decapSs: toHex(await kem.decap({ recipientKey: kp.privateKey, enc: hexBytes(v.ct).buffer })) === v.ss,
  };
};
