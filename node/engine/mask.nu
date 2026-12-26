# mask.nu: the text a release prints or keeps of what the cluster and the app said, with credentials hidden (PRONTO-4872). Its own module, so that release.nu can run it in a
# child process: a regex that fails there (a panic of the regex engine's backtracking limit cannot be caught by a `try`) must never be able to stop a rollback.

# The text with credentials hidden. A pattern cannot know every form, so it errs toward hiding: from a sensitive name (password, secret, token, cookie, session,
# signature, credential, authorization, dsn, key, and a name that holds one: `AWS_SECRET_ACCESS_KEY`, `db_key`; and `auth`, `_auth`, `jwt`, `sig` as whole names) through the
# separator that follows it (`=`, `:`, `,`, `=>`, `%3D`, `%3A`, or whitespace and a quote, with a quote or an escaped quote before it) to the end of the line is hidden; so is a URL's userinfo up to the last
# `@` of its token (with a scheme or without: `user:pass@host`, but never the `@` of an image's `@sha256:` digest, which is masked as a long token alone), an email address, a flag's value (`--password x`), a bearer or basic header, a JSON web token, the well
# known token prefixes, any run of 40 or more token characters, and a private key block. Control characters go too (a log's colours). What it does not cover is said in node/README.md.
export def mask-credentials [text: string]: nothing -> string {
	$text
	| str replace -r -a '\x1b\[[0-9;]*[A-Za-z]' ''
	| str replace -r -a '[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]' ' '
	| str replace -r -a r#'(?s)-----BEGIN [A-Z0-9 ]*PRIVATE KEY[A-Z0-9 ]*-----.*?(?:-----END [A-Z0-9 ]*PRIVATE KEY[A-Z0-9 ]*-----|$)'# '***private key***'
	| str replace -a '@sha256:' (char -u e000)
	| str replace -r -a r#'(?i)([a-z][a-z0-9+.-]{0,30}://)\S{0,512}@'# '${1}***@'
	| str replace -r -a r#'(?i)\b[a-z0-9._~%+-]{1,64}:[^\s@/]{1,256}@'# '***@'
	| str replace -r -a r#'(?i)[a-z0-9._%+-]{1,64}@[a-z0-9-]{1,63}(?:\.[a-z0-9-]{1,63}){1,8}'# '***@***'
	| str replace -r -a r#'(?i)(--?[a-z0-9_-]{0,48}(?:pass|pwd|secret|token|key|cookie|session|signature|credential|dsn)[a-z0-9_-]{0,48}[ =]+)\S+'# '${1}***'
	| str replace -r -a r#'(?i)(name["']?\s*[:=]\s*["']?[a-z0-9_.-]{0,64}(?:pass|pwd|secret|token|key|cookie|session|signature|credential|authorization|dsn)[a-z0-9_.-]{0,64}["']?\s*[,/;]?\s*["']?value["']?\s*[:=]\s*)[^\n]*'# '${1}***'
	| str replace -r -a r#'(?i)([a-z0-9_.-]{0,64}(?:pass|pwd|secret|token|cookie|session|signature|credential|authorization|dsn|key)[a-z0-9_.-]{0,64}(?:\\{0,3}["'])?\s*(?:=>|[:=,]|%3[ad]))[^\n]*'# '${1}***'
	| str replace -r -a r#'(?i)([a-z0-9_.-]{0,64}(?:pass|pwd|token)[a-z0-9_.-]{0,64}\s+["'])[^\n]*'# '${1}***'
	| str replace -r -a r#'(?i)([a-z0-9._-]{0,64}(?:auth|jwt|sig)\s*(?:=|%3[ad]))[^\n]*'# '${1}***'
	| str replace -r -a r#'(?i)([a-z0-9.]{0,64}_auth\s*:|\\{0,3}"(?:auth|jwt|sig)\\{0,3}"\s*:\s*\\{0,3}["'])[^\n]*'# '${1}***'
	| str replace -r -a r#'(?i)\b(bearer|basic|token)\s+[a-z0-9._~+/=-]{8,}'# '${1} ***'
	| str replace -r -a r#'\b(?:gh[pousr]_|github_pat_|glpat-|xox[abprs]-|sk-|sk_live_|pk_live_|AKIA|ASIA|AIza)[A-Za-z0-9_-]{8,}'# '***'
	| str replace -r -a r#'\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]*'# '***'
	| str replace -a (char -u e000) '@sha256:'
	| str replace -r -a r#'[A-Za-z0-9+/_-]{40,}={0,2}'# '***'
}

# A message that is printed (or kept as one): its lines are joined first, so that hiding to the end of the line covers the lines after it too, then it is masked.
export def mask-message [text: string]: nothing -> string {
	mask-credentials ($text | str replace -r -a '\s*[\r\n]+\s*' ' / ')
}
