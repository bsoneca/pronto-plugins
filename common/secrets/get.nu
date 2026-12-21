#!/usr/bin/env nu
# Print one value of a SOPS file's Secret to stdout, byte for byte, for a pipe or a $(...) to read
# (PRONTO-155): what this Mac's scripts once read from Secret Manager. Decrypted in memory with the
# Keychain key (common/secrets/sops.nu); never saved.
#
# Exit 3: the file decrypted and the Secret or the key is not in it, and for nothing else (any other failure exits 1, or what
# nu gives), so a caller that makes the value when it is absent keys on 3 and never on a message.
#
#   nu common/secrets/get.nu <file> <secret> <key>
use sops.nu [decrypt]

def main [file: string, secret: string, key: string] {
	let docs = (decrypt $file | from yaml | if (($in | describe) =~ "^(list|table)") { $in } else { [$in] })
	let doc = ($docs | where {|d| $d.metadata.name == $secret } | get -o 0)
	if $doc == null { print -e $"($file) has no Secret ($secret)"; exit 3 }
	let value = ($doc.data? | default {} | get -o $key)
	if $value == null { print -e $"($secret) in ($file) has no key ($key)"; exit 3 }
	$value | decode base64 | ^cat
}
