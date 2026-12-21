#!/usr/bin/env nu
# Put one value, read from stdin, into a SOPS file's Secret, byte for byte (PRONTO-155): for values
# no Secret Manager holds, or a value made here (a key, a token) that the file now keeps.
#
#   <command that prints the value> | nu common/secrets/put.nu <file> <secret> <key>
#
# Makes the Secret if the file lacks it and keeps its other keys and the file's other Secrets as
# they were. The value moves through pipes only: never an argument, never written in plain text.
use sops.nu [sops-bin age-key]

def main [file: string, secret: string, key: string] {
	if not ($file | str ends-with ".enc.yaml") { error make {msg: $"($file) is not a secrets.<environment>.enc.yaml"} }
	let value = (open --raw /dev/stdin | into binary)
	if ($value | bytes length) == 0 { error make {msg: "no value on stdin"} }
	let bin = (sops-bin)
	let docs = if ($file | path exists) {
		with-env {SOPS_AGE_KEY: (age-key)} { ^$bin -d $file } | from yaml
			| if (($in | describe) =~ "^(list|table)") { $in } else { [$in] }
	} else { [] }
	let old = ($docs | where {|d| $d.metadata.name == $secret } | get -o 0 | default {apiVersion: "v1", kind: "Secret", metadata: {name: $secret}, type: "Opaque", data: {}})
	let doc = ($old | upsert data (($old.data? | default {}) | upsert $key ($value | encode base64)))
	let all = ($docs | where {|d| $d.metadata.name != $secret } | append $doc)
	let plain = ($all | each {|d| $d | to yaml } | str join "---\n")
	$plain | ^$bin encrypt --filename-override $file --input-type yaml --output-type yaml /dev/stdin | save -f $file
	print -e $"($file): ($secret).($key) put; (($all | length)) Secrets in all"
}
