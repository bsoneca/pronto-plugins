source ../../release_test.nu
use ../../tenant.nu

def test_a_tenant_runs_no_beforejobs_hook_and_quiesces_nothing [] {
	print "test a tenant's refusals name beforeJobs and quiesce..."
	let node = {hooks: {afterJobs: [], beforeJobs: [["x"]]}, quiesce: {deployments: [], seconds: 90}}
	let d = (mktemp -d -t node-tenant.XXXXXX | str trim)
	let hook = (try { tenant tenant-refusals $d $node; "no" } catch {|e| $e.msg })
	assert (has $hook "a tenant's release runs no hooks") $hook
	let q = (try { tenant tenant-refusals $d ($node | upsert hooks.beforeJobs [] | upsert quiesce.deployments ["a-crud"]); "no" } catch {|e| $e.msg })
	assert (has $q "a tenant's release quiesces nothing") $q
	let electric = (try { tenant tenant-refusals $d ($node | upsert hooks.beforeJobs [] | upsert database {stopElectric: true}); "no" } catch {|e| $e.msg })
	assert (has $electric "a tenant's release stops no Electric") $electric
	assert equal (try { tenant tenant-refusals $d ($node | upsert hooks.beforeJobs [] | upsert database {stopElectric: false}); "ok" } catch {|e| $e.msg }) "ok"
	rm -rf $d
}

def test_a_migrating_clusters_secret_is_written_by_the_release_but_never_read_by_its_workloads [] {
	print "test the Secret of a Cluster the release migrates off the superuser lifts the ExternalSecret-write guard alone: a workload or a template source that reads it is still refused (PRONTO-2260)..."
	let w = (tenant-world)
	let es = '{apiVersion: external-secrets.io/v1beta1, kind: ExternalSecret, metadata: {name: legacy-su, namespace: ns}, spec: {target: {creationPolicy: Owner}}}'
	let dep = '{apiVersion: apps/v1, kind: Deployment, metadata: {name: d, namespace: ns}, spec: {template: {spec: {containers: [{name: c, image: "127.0.0.1:5000/ns/x:1", env: [{name: P, valueFrom: {secretKeyRef: {name: legacy-su, key: password}}}]}]}}}}'
	let tpl = '{apiVersion: external-secrets.io/v1beta1, kind: ExternalSecret, metadata: {name: other, namespace: ns}, spec: {target: {creationPolicy: Owner, template: {templateFrom: [{secret: {name: legacy-su}}]}}}}'
	let kinds = "[external-secrets.io/v1beta1/ExternalSecret apps/v1/Deployment]"
	let rows = [
		{why: "an ExternalSecret writes it, not lifted", object: $es, lifted: "[]", refused: "writes a Secret that holds a database's superuser password"}
		{why: "an ExternalSecret writes it, lifted", object: $es, lifted: "[legacy-su]", refused: null}
		{why: "a Deployment reads it, lifted", object: $dep, lifted: "[legacy-su]", refused: "reads the secret(s) legacy-su"}
		{why: "an ExternalSecret takes it as a template source, lifted", object: $tpl, lifted: "[legacy-su]", refused: "takes the secret(s) legacy-su as a template source"}
	]
	for row in $rows {
		let r = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-objects [($row.object)] {namespace: ns, name: app} ($kinds) [] [legacy-su] ($row.lifted)")
		if $row.refused == null {
			assert equal $r.exit_code 0 $"($row.why): refused: ($r.stderr)"
		} else {
			assert ($r.exit_code != 0) $"($row.why): not refused"
			assert (has $r.stderr $row.refused) $"($row.why): ($r.stderr)"
		}
	}
	rm -rf $w.dir
}

def test_a_tenants_cache_mounts_are_its_namespaces_own_and_its_frontend_is_the_built_in_one [] {
	print "test a tenant's Dockerfile has each cache mount's id made <namespace>/<its id, or its target when it names none>, in every flag of a RUN and across continuation lines, and a variable in a mount flag, a quoted one, a `# syntax=` directive and a --mount with no = are refused (PRONTO-1945)..."
	let ns = "studio-owner-game-1a2b3c4d"
	# an id, no id, a target spelled dst, other fields kept, a bind mount left as it is
	let one = ("FROM base\nRUN --mount=type=cache,target=/root/.npm,id=npm,sharing=locked npm ci\n" | tenant stage-dockerfile $ns)
	assert equal $one $"FROM base\nRUN --mount=type=cache,target=/root/.npm,sharing=locked,id=($ns)/npm npm ci\n"
	let none = ("RUN --mount=type=cache,target=/root/.cache/go-build go build\n" | tenant stage-dockerfile $ns)
	assert equal $none $"RUN --mount=type=cache,target=/root/.cache/go-build,id=($ns)//root/.cache/go-build go build\n"
	let dst = ("RUN --mount=type=cache,dst=/var/cache/apt apt-get update\n" | tenant stage-dockerfile $ns)
	assert equal $dst $"RUN --mount=type=cache,dst=/var/cache/apt,id=($ns)//var/cache/apt apt-get update\n"
	let bind = ("RUN --mount=type=bind,source=a,target=/b cat /b\n" | tenant stage-dockerfile $ns)
	assert equal $bind "RUN --mount=type=bind,source=a,target=/b cat /b\n"
	# several flags on one RUN, on continuation lines, one a prefix of another
	let many = ("RUN --mount=type=cache,target=/a \\\n    --mount=type=cache,target=/a,sharing=private \\\n    --mount=type=bind,source=s,target=/s \\\n    make\n" | tenant stage-dockerfile $ns)
	assert equal $many $"RUN --mount=type=cache,target=/a,id=($ns)//a \\\n    --mount=type=cache,target=/a,sharing=private,id=($ns)//a \\\n    --mount=type=bind,source=s,target=/s \\\n    make\n"
	# two tenants' same target are two ids
	let other = ("RUN --mount=type=cache,target=/root/.npm npm ci\n" | tenant stage-dockerfile "studio-other-game-0")
	assert (($other | str contains "id=studio-other-game-0//root/.npm") and not ($other | str contains $ns))
	# buildkit reads a flag, a key and a type in any case: all of them are rewritten
	let upper = ("RUN --MOUNT=TYPE=CACHE,TARGET=/a npm ci\n" | tenant stage-dockerfile $ns)
	assert equal $upper $"RUN --mount=type=cache,target=/a,id=($ns)//a npm ci\n" "an upper-case flag, key and type"
	let mixed = ("RUN --mount=type=Cache,target=/a,ID=x,Sharing=locked npm ci\n" | tenant stage-dockerfile $ns)
	assert equal $mixed $"RUN --mount=type=cache,target=/a,sharing=locked,id=($ns)/x npm ci\n" "a mixed-case type and keys"
	# the official frontend's directive is dropped, a BOM with it; the built-in frontend builds the rest
	assert equal ("# syntax=docker/dockerfile:1\nFROM base\n" | tenant stage-dockerfile $ns) "FROM base\n"
	assert equal ("\u{FEFF}# syntax=docker/dockerfile:1.7@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nFROM base\n" | tenant stage-dockerfile $ns) "FROM base\n"
	assert equal ("\u{FEFF}FROM base\n" | tenant stage-dockerfile $ns) "FROM base\n" "a BOM is not written back"
	# literal content is preserved byte for byte: a heredoc body, a comment, a command's arguments and another instruction's text are no mount flags
	let heredoc = "FROM base\nCOPY <<EOF /doc.md\nRun it with --mount=type=cache,target=/cache\nand a standalone --mount here\n# syntax=evil/frontend\nEOF\nRUN echo --mount=type=cache,target=/x\n# RUN --mount=type=cache,target=/y\nLABEL note=\"--mount=type=cache,target=/z\"\n"
	assert equal ($heredoc | tenant stage-dockerfile $ns) $heredoc "a heredoc body, a comment, a RUN's arguments and a LABEL are left as they are"
	let run_heredoc = "RUN --mount=type=cache,target=/a <<EOF\nmake --mount=type=cache,target=/b\nEOF\n"
	assert equal ($run_heredoc | tenant stage-dockerfile $ns) $"RUN --mount=type=cache,target=/a,id=($ns)//a <<EOF\nmake --mount=type=cache,target=/b\nEOF\n" "a RUN's flags are rewritten, its heredoc body is not"
	# a `# syntax=` that is no leading directive is a comment to buildkit and is left as it is
	assert equal ("FROM base\n# syntax=evil/frontend\nRUN true\n" | tenant stage-dockerfile $ns) "FROM base\n# syntax=evil/frontend\nRUN true\n"
	# two targets are two ids
	let two = ("RUN --mount=type=cache,target=/a/b true\nRUN --mount=type=cache,target=/a_b true\n" | tenant stage-dockerfile $ns)
	assert equal $two $"RUN --mount=type=cache,target=/a/b,id=($ns)//a/b true\nRUN --mount=type=cache,target=/a_b,id=($ns)//a_b true\n"
	# ONBUILD RUN is a RUN
	assert equal ("ONBUILD RUN --mount=type=cache,target=/a true\n" | tenant stage-dockerfile $ns) $"ONBUILD RUN --mount=type=cache,target=/a,id=($ns)//a true\n"
	# the reviewer's probes (pp#589): an instruction keyword in any case, a flag scan buildkit's continuation rules do not stop early, a heredoc only where buildkit opens one
	let lower = ("run --mount=type=cache,target=/a,id=victim true\n" | tenant stage-dockerfile $ns)
	assert equal $lower $"run --mount=type=cache,target=/a,id=($ns)/victim true\n" "a lower-case run"
	assert equal ("Run --mount=type=cache,target=/a,id=victim true\n" | tenant stage-dockerfile $ns) $"Run --mount=type=cache,target=/a,id=($ns)/victim true\n" "a mixed-case Run"
	assert equal ("onbuild run --mount=type=cache,target=/a true\n" | tenant stage-dockerfile $ns) $"onbuild run --mount=type=cache,target=/a,id=($ns)//a true\n" "a lower-case onbuild run"
	# a backslash with spaces after it, and a comment or a blank line in a continuation, do not end the flags
	let spaced = ("RUN --mount=type=cache,target=/a \\  \n --mount=type=cache,target=/b,id=victim true\n" | tenant stage-dockerfile $ns)
	assert equal $spaced $"RUN --mount=type=cache,target=/a,id=($ns)//a \\  \n --mount=type=cache,target=/b,id=($ns)/victim true\n" "a backslash and spaces"
	let commented = ("RUN --mount=type=cache,target=/a \\\n# c\n --mount=type=cache,target=/b,id=victim true\n" | tenant stage-dockerfile $ns)
	assert equal $commented $"RUN --mount=type=cache,target=/a,id=($ns)//a \\\n# c\n --mount=type=cache,target=/b,id=($ns)/victim true\n" "a comment in a continuation"
	let blanked = ("RUN --mount=type=cache,target=/a \\\n\n --mount=type=cache,target=/b,id=victim true\n" | tenant stage-dockerfile $ns)
	assert equal $blanked $"RUN --mount=type=cache,target=/a,id=($ns)//a \\\n\n --mount=type=cache,target=/b,id=($ns)/victim true\n" "a blank line in a continuation"
	# a heredoc is opened by RUN, COPY and ADD, by a word that begins with <<: a LABEL's quoted <<EOF or `a<<EOF` opens none, so the mount after it is a flag
	let label = ("FROM b\nLABEL x=\"<<EOF\"\nRUN --mount=type=cache,target=/a,id=victim true\nEOF\n" | tenant stage-dockerfile $ns)
	assert equal $label $"FROM b\nLABEL x=\"<<EOF\"\nRUN --mount=type=cache,target=/a,id=($ns)/victim true\nEOF\n" "a LABEL opens no heredoc"
	let glued = (try { "FROM b\nRUN echo a<<EOF\nRUN --mount=type=cache,target=/a,id=victim true\nEOF\n" | tenant stage-dockerfile $ns; "admitted" } catch {|e| $e.msg })
	assert (($glued != "admitted") and ($glued | str contains "not a plain heredoc word")) $"a<<EOF is an ambiguous word and is refused: ($glued)"
	# a terminator is exact, and with <<- only leading tabs are dropped: an indented EOF does not close a plain <<EOF
	let indented = ("FROM b\nRUN <<EOF\n  EOF\nRUN --mount=type=cache,target=/x true\nEOF\nRUN --mount=type=cache,target=/y true\n" | tenant stage-dockerfile $ns)
	assert equal $indented $"FROM b\nRUN <<EOF\n  EOF\nRUN --mount=type=cache,target=/x true\nEOF\nRUN --mount=type=cache,target=/y,id=($ns)//y true\n" "an indented EOF does not end a plain heredoc"
	let dashed = ("FROM b\nRUN <<-EOT\n\techo hi\n\tEOT\nRUN --mount=type=cache,target=/a true\n" | tenant stage-dockerfile $ns)
	assert equal $dashed $"FROM b\nRUN <<-EOT\n\techo hi\n\tEOT\nRUN --mount=type=cache,target=/a,id=($ns)//a true\n" "<<- drops leading tabs of its terminator"
	# an exec-form RUN, a continued command with no flags and a RUN with no trailing newline are left or rewritten as they should be
	assert equal ("FROM b\nRUN [\"sh\",\"-c\",\"--mount=x\"]\n" | tenant stage-dockerfile $ns) "FROM b\nRUN [\"sh\",\"-c\",\"--mount=x\"]\n"
	assert equal ("FROM b\nRUN apt-get update && \\\n    apt-get install -y x\n" | tenant stage-dockerfile $ns) "FROM b\nRUN apt-get update && \\\n    apt-get install -y x\n"
	assert equal ("FROM b\nRUN --mount=type=cache,target=/a true" | tenant stage-dockerfile $ns) $"FROM b\nRUN --mount=type=cache,target=/a,id=($ns)//a true"
	# a quoted multiword heredoc name is not a plain heredoc word: refused (the name allowlist), never guessed
	for text in ["FROM b\nCOPY <<'END DOC' /doc\nEND\nRUN --mount=type=cache,target=/cache true\nEND DOC\n" "FROM b\nRUN <<\"A B\"\nA\nRUN --mount=type=cache,target=/c true\nA B\n"] {
		let r = (try { $text | tenant stage-dockerfile $ns; "admitted" } catch {|e| $e.msg })
		assert (($r != "admitted") and ($r | str contains "not a plain heredoc word")) $"a multiword name: ($r)"
	}
	let comment_flag = ("FROM b\nRUN --mount=type=cache,target=/a \\\n# --mount is optional\n echo ok\n" | tenant stage-dockerfile $ns)
	assert equal $comment_flag $"FROM b\nRUN --mount=type=cache,target=/a,id=($ns)//a \\\n# --mount is optional\n echo ok\n" "a standalone --mount in a continuation comment is skipped, as buildkit skips it"
	let comment_eq = ("RUN --mount=type=cache,target=/a \\\n# --mount=type=cache,target=/b,id=x\n --mount=type=cache,target=/c true\n" | tenant stage-dockerfile $ns)
	assert equal $comment_eq $"RUN --mount=type=cache,target=/a,id=($ns)//a \\\n# --mount=type=cache,target=/b,id=x\n --mount=type=cache,target=/c,id=($ns)//c true\n" "a mount in a continuation comment is not rewritten"
	# a directive an earlier strip leaves at the head is read on the final bytes: a BOM that was internal until the official line went
	for text in ["# syntax=docker/dockerfile:1\n\u{FEFF}# syntax=evil/frontend\nFROM base\n" "// syntax=docker/dockerfile:1\n\u{FEFF}# syntax=evil/frontend\nFROM base\n"] {
		let r = (try { $text | tenant stage-dockerfile $ns; "admitted" } catch {|e| $e.msg })
		assert (($r != "admitted") and ($r | str contains "`# syntax=` directive")) $"a BOM-prefixed directive under an approved one: ($r)"
	}
	# Opus review of pp#594: the engine's placeholders are reserved, and a heredoc word is read as buildkit reads it or refused
	for row in [
		{why: "the comment placeholder smuggles a mount out of a comment", text: "FROM b\nRUN --mount=type=tmpfs,target=/__TENANT_COMMENT_0__ \\\n#x --mount=type=cache,target=/y,id=victim echo #\n true\n", says: "a word the engine's staging keeps for itself"}
		{why: "the mount placeholder", text: "FROM b\nRUN --mount=type=bind,target=/__TENANT_MOUNT_0__ --mount=type=cache,target=/a,id=victim true\n", says: "a word the engine's staging keeps for itself"}
		{why: "a heredoc word split by a continuation (buildkit reads the name #AB)", text: "FROM b\nRUN cat <<#A\\\nB\n#AB\nRUN --mount=type=cache,target=/x,id=../victim true\n#A\n", says: "`<<` in a RUN, COPY or ADD with a continuation line"}
		{why: "a heredoc name with a backslash (buildkit reads #EOF)", text: "FROM b\nRUN cat <<#E\\OF\n#EOF\nRUN --mount=type=cache,target=/x,id=../victim true\n#E\\OF\n", says: "not a plain heredoc word"}
		{why: "a word joined to the next line's << (buildkit reads a<<#X, no heredoc)", text: "FROM b\nRUN echo a\\\n<<#X\nRUN --mount=type=cache,target=/x,id=../victim true\n#X\n", says: "`<<` in a RUN, COPY or ADD with a continuation line"}
		{why: "a file descriptor before <<, which buildkit reads as a heredoc, hiding a second heredoc", text: "FROM b\nRUN cat 3<<#E\nRUN cat <<#Y\n#E\nRUN --mount=type=cache,target=/x,id=../victim true\n#Y\n", says: "not a plain heredoc word"}
		{why: "a heredoc with a continuation in a COPY", text: "FROM b\nCOPY <<EOF \\\n  /x\nhello\nEOF\n", says: "`<<` in a RUN, COPY or ADD with a continuation line"}
		{why: "a < and a < joined across a continuation", text: "FROM b\nRUN cat <\\\n<#A\n#A\n", says: "`<<` in a RUN, COPY or ADD with a continuation line"}
		{why: "a quoted name joined across a continuation", text: "FROM b\nRUN cat <<'A\\\nB'\nAB\nRUN --mount=type=cache,target=/x,id=../v true\n", says: "`<<` in a RUN, COPY or ADD with a continuation line"}
		{why: "a mixed-quote heredoc name", text: "FROM b\nRUN cat <<'#E\"F'\n#E\"F\nRUN --mount=type=cache,target=/x,id=../victim true\n#EF\n", says: "not a plain heredoc word"}
		{why: "a dollar sign in a heredoc name", text: "FROM b\nRUN cat <<#E$X\n#E\nRUN --mount=type=cache,target=/x,id=../victim true\n#E$X\n", says: "not a plain heredoc word"}
		{why: "a heredoc in an ONBUILD", text: "FROM b\nONBUILD RUN cat <<#Y\nRUN --mount=type=cache,target=/x,id=../victim true\n#Y\n", says: "`<<` in an ONBUILD instruction"}
		{why: "a plain heredoc in an ONBUILD", text: "FROM b\nONBUILD RUN cat <<EOF\nhi\nEOF\n", says: "`<<` in an ONBUILD instruction"}
		{why: "a continuation ended by a form feed", text: "FROM b\nRUN echo hi \\\u{0C}\nRUN --mount=type=cache,target=/x,id=../victim true\n", says: "control character"}
		{why: "a continuation ended by a no-break space", text: "FROM b\nRUN echo hi \\\u{A0}\nRUN --mount=type=cache,target=/x,id=../victim true\n", says: "non-ASCII white space"}
		{why: "a heredoc terminator with two carriage returns", text: "FROM b\nRUN cat <<Y\nY\r\r\nRUN --mount=type=cache,target=/x,id=../victim true\nY\n", says: "carriage return"}
		{why: "a lone carriage return", text: "FROM b\rRUN true\n", says: "carriage return"}
		{why: "a vertical tab", text: "FROM b\nRUN echo\u{0B}hi\n", says: "control character"}
		{why: "an ideographic space", text: "FROM b\nRUN echo\u{3000}hi\n", says: "non-ASCII white space"}
		{why: "a here-string", text: "FROM b\nRUN cat <<<#Y\nRUN --mount=type=cache,target=/x,id=../victim true\n#Y\n", says: "not a plain heredoc word"}
		{why: "a frontend directive after a shebang and a BOM", text: "#!x\n\u{FEFF}# syntax=evil/f\nFROM b\n", says: "`# syntax=` directive"}
		{why: "an approved directive, then a JSON frontend", text: "# syntax=docker/dockerfile:1\n{\"syntax\":\"evil/f\"}\n", says: "is JSON"}
	] {
		let r = (try { $row.text | tenant stage-dockerfile $ns; "admitted" } catch {|e| $e.msg })
		assert (($r != "admitted") and ($r | str contains $row.says)) $"($row.why): ($r)"
	}
	let fd = ("FROM b\nRUN cat 3<<E\nRUN cat <<-Y\nE\nRUN --mount=type=cache,target=/x true\n" | tenant stage-dockerfile $ns)
	assert equal $fd $"FROM b\nRUN cat 3<<E\nRUN cat <<-Y\nE\nRUN --mount=type=cache,target=/x,id=($ns)//x true\n" "an fd-prefixed heredoc has a body, which is content; what follows it is an instruction again"
	let ordinary = "# syntax=docker/dockerfile:1\nFROM node:22 AS build\nWORKDIR /app\nCOPY package.json ./\nRUN --mount=type=cache,target=/root/.npm \\\n    npm ci\nCOPY <<EOF /etc/x.conf\nhello\nEOF\nRUN <<-EOT\n\techo hi\n\tEOT\nRUN apt-get update && \\\n    # comment\n    apt-get install -y curl\n"
	assert equal ($ordinary | tenant stage-dockerfile $ns) $"FROM node:22 AS build\nWORKDIR /app\nCOPY package.json ./\nRUN --mount=type=cache,target=/root/.npm,id=($ns)//root/.npm \\\n    npm ci\nCOPY <<EOF /etc/x.conf\nhello\nEOF\nRUN <<-EOT\n\techo hi\n\tEOT\nRUN apt-get update && \\\n    # comment\n    apt-get install -y curl\n" "an ordinary Dockerfile: the official directive dropped, the mount rewritten, the heredocs and the continued commands as they were"
	# the plain forms still pass: <<EOF, <<-EOT, <<'EOT', <<"EOT", and a quoted << in a command
	for form in ["<<EOF" "<<-EOF" "<<'EOF'" "<<-'EOT'" "<<\"EOF\"" "2<<E_1"] {
		let text = $"FROM b\nRUN cat ($form) > /x\nhello\nEOF\nEOT\nE_1\nRUN --mount=type=cache,target=/a true\n"
		let got = (try { $text | tenant stage-dockerfile $ns } catch {|e| $"REFUSED: ($e.msg)" })
		assert (not ($got | str starts-with "REFUSED")) $"($form) was refused: ($got)"
	}
	let crlf = ("FROM b\r\nRUN cat <<EOF\r\nhi\r\nEOF\r\nRUN --mount=type=cache,target=/a true\r\n" | tenant stage-dockerfile $ns)
	assert ($crlf | str contains $"id=($ns)//a") "a CRLF Dockerfile is staged"
	assert equal ("FROM b\nRUN echo \"<<#Y\"\nRUN --mount=type=cache,target=/x true\n" | tenant stage-dockerfile $ns) $"FROM b\nRUN echo \"<<#Y\"\nRUN --mount=type=cache,target=/x,id=($ns)//x true\n" "a quoted << is no heredoc word"
	# a Dockerfile with no cache mount is left as it is
	assert equal ("FROM base\nRUN echo hi\n" | tenant stage-dockerfile $ns) "FROM base\nRUN echo hi\n"
	for row in [
		{why: "a variable in the id", text: "RUN --mount=type=cache,target=/a,id=$ID x\n", says: "names a variable"}
		{why: "a variable in the target", text: "RUN --mount=type=cache,target=${T} x\n", says: "names a variable"}
		{why: "a quoted flag", text: "RUN --mount=type=cache,target=\"/a\" x\n", says: "with a quote or an escape character"}
		{why: "a cache mount with no target", text: "RUN --mount=type=cache,id=x y\n", says: "names no target"}
		{why: "a syntax directive", text: "# syntax=ghcr.io/evil/frontend:1\nFROM base\n", says: "`# syntax=` directive"}
		{why: "a syntax directive with spaces", text: "#  syntax = evil/frontend\nFROM base\n", says: "`# syntax=` directive"}
		{why: "a mount flag with a space", text: "RUN --mount type=cache,target=/a x\n", says: "--mount without"}
		{why: "a lower-case run with a --mount that has no =", text: "run --mount type=cache,target=/a true\n", says: "--mount without"}
		{why: "a mount that repeats type (buildkit takes the last)", text: "RUN --mount=type=bind,type=cache,target=/a,id=victim true\n", says: "repeats type"}
		{why: "a mount that repeats id", text: "RUN --mount=type=cache,target=/a,id=x,id=y true\n", says: "repeats id"}
		{why: "a mount that repeats its target", text: "RUN --mount=type=cache,target=/a,target=/b true\n", says: "repeats target"}
		{why: "a mount that names target and dst", text: "RUN --mount=type=cache,target=/a,dst=/b true\n", says: "repeats target"}
		{why: "a syntax directive after a BOM", text: "\u{FEFF}# syntax=evil/frontend\nFROM base\n", says: "`# syntax=` directive"}
		{why: "a // syntax directive", text: "//syntax=evil/frontend\nFROM base\n", says: "`# syntax=` directive"}
		{why: "a // syntax directive with spaces", text: "// syntax = evil/frontend\nFROM base\n", says: "`# syntax=` directive"}
		{why: "a syntax directive that names another frontend of docker's", text: "# syntax=docker/dockerfile-upstream:master\nFROM base\n", says: "`# syntax=` directive"}
		{why: "a JSON Dockerfile", text: "{\"syntax\": \"evil/frontend\"}", says: "is JSON"}
		{why: "an approved directive hiding a JSON frontend: the strip leaves JSON at the head of the file", text: "# syntax=docker/dockerfile:1\n{\"syntax\":\"evil/frontend\"}", says: "is JSON"}
		{why: "an approved directive after a shebang hiding a JSON frontend", text: "#!/x\n# syntax=docker/dockerfile:1\n{\"syntax\":\"evil/frontend\"}", says: "is JSON"}
		{why: "an approved directive after a BOM hiding a JSON frontend", text: "\u{FEFF}# syntax=docker/dockerfile:1\n  {\"syntax\":\"evil/frontend\"}", says: "is JSON"}
		{why: "a syntax directive after comments and blank lines at the head", text: "# a comment\n\n// syntax=evil/frontend\nFROM base\n", says: "`# syntax=` directive"}
		{why: "a mount with no = in a RUN's flags", text: "RUN --mount type=cache,target=/a true\n", says: "--mount without"}
		{why: "a JSON Dockerfile after a shebang line, which buildkit drops before it reads the JSON", text: "#!/x\n{\"syntax\":\"evil/frontend\"}", says: "is JSON"}
		{why: "a JSON Dockerfile after a BOM and a shebang line", text: "\u{FEFF}#!/x\n  {\"syntax\":\"evil/frontend\"}", says: "is JSON"}
		{why: "a mount with an escape character, whose continuation line appends a second id", text: "RUN --mount=type=cache,target=/a,\\\nid=x y\n", says: "with a quote or an escape character"}
		{why: "a mount with a backtick", text: "RUN --mount=type=cache,target=/a,`\nid=x y\n", says: "with a quote or an escape character"}
		{why: "an escape directive", text: "# escape=`\nFROM base\n", says: "`escape=` directive"}
		{why: "an id with ..", text: "RUN --mount=type=cache,target=/a,id=../other x\n", says: "with `..` or `/` in it"}
		{why: "an id with a slash", text: "RUN --mount=type=cache,target=/a,id=other/x x\n", says: "with `..` or `/` in it"}
	] {
		let r = (try { $row.text | tenant stage-dockerfile $ns; "admitted" } catch {|e| $e.msg })
		assert (($r | str contains $row.says) and ($r != "admitted")) $"($row.why): ($r)"
	}
}

def test_a_tenants_release_builds_only_the_requested_services_and_what_they_build_from [] {
	print "test a tenant's release reads, stages and bakes only the requested services and their depends_on, service: and target: contexts: an unrelated service with build secrets does not block it (PRONTO-2206)..."
	let ci = {build: {context: ., secrets: [token]}, profiles: [ci]}
	let web = {build: {context: .}}
	let project = {services: {web: $web, ci: $ci}} | to yaml
	let kept = ($project | tenant build-closure [web] | from yaml | get services | columns)
	assert equal $kept [web] "an unrelated CI service is outside the set"
	$project | tenant build-closure [web] | tenant check-build-keys
	let ci_asked = (try { $project | tenant build-closure [web ci] | tenant check-build-keys; "admitted" } catch {|e| $e.msg })
	assert (($ci_asked != "admitted") and ($ci_asked | str contains "secrets")) $"a requested service with a secret is refused: ($ci_asked)"
	# a dependency of a requested service is part of the set, and is validated
	for dep in [
		{why: "depends_on as a list", web: {build: {context: .}, depends_on: [db]}}
		{why: "depends_on as a mapping", web: {build: {context: .}, depends_on: {db: {condition: service_started}}}}
		{why: "a service: context as a mapping", web: {build: {context: ., additional_contexts: {base: "service:db"}}}}
		{why: "a target: context as a list", web: {build: {context: ., additional_contexts: ["base=target:db"]}}}
	] {
		let doc = ({services: {web: $dep.web, db: {build: {context: ., secrets: [token]}}, other: $ci}} | to yaml)
		let closure = ($doc | tenant build-closure [web])
		assert equal ($closure | from yaml | get services | columns | sort) [db web] $"($dep.why): the set"
		let r = (try { $closure | tenant check-build-keys; "admitted" } catch {|e| $e.msg })
		assert (($r != "admitted") and ($r | str contains "secrets")) $"($dep.why): a dependency with a secret is refused: ($r)"
	}
	# the closure is taken after the release tree, which renames service:<x>-served to service:<x>-served-release: the set has the renamed service, and it is validated
	let served = ({services: {web: {build: {context: ., additional_contexts: {s: "service:web-served-release"}}}, "web-served-release": {build: {context: ., secrets: [token]}}, "web-served": {build: {context: .}}, ci: $ci}} | to yaml)
	let served_closure = ($served | tenant build-closure [web])
	assert equal ($served_closure | from yaml | get services | columns | sort) [web web-served-release] "web and the renamed served service"
	let served_r = (try { $served_closure | tenant check-build-keys; "admitted" } catch {|e| $e.msg })
	assert (($served_r != "admitted") and ($served_r | str contains "secrets")) $"a served-release service with a secret is refused: ($served_r)"
	# a service: context in a list, a target: context in a mapping, a depends_on cycle and a missing requested service
	let listed = ({services: {web: {build: {context: ., additional_contexts: ["a=service:db"]}}, db: {build: {context: .}}, ci: $ci}} | to yaml)
	assert equal ($listed | tenant build-closure [web] | from yaml | get services | columns | sort) [db web] "service: in a list"
	let mapped = ({services: {web: {build: {context: ., additional_contexts: {a: "target:db"}}}, db: {build: {context: .}}, ci: $ci}} | to yaml)
	assert equal ($mapped | tenant build-closure [web] | from yaml | get services | columns | sort) [db web] "target: in a mapping"
	let cycle = ({services: {a: {build: {context: .}, depends_on: [b]}, b: {build: {context: .}, depends_on: [a]}, ci: $ci}} | to yaml)
	assert equal ($cycle | tenant build-closure [a] | from yaml | get services | columns | sort) [a b] "a depends_on cycle ends"
	let missing = ({services: {web: $web}} | to yaml)
	assert equal ($missing | tenant build-closure [web nope] | from yaml | get services | columns) [web] "a requested service the project does not have is left to bake to refuse"
	# the keys that name another service at run time only are dropped, so none names a service left out
	let runtime = ({services: {web: {build: {context: .}, network_mode: "service:ci", ipc: "service:ci", pid: "service:ci", volumes_from: [ci], links: [ci], external_links: [ci]}, ci: $ci}} | to yaml | tenant build-closure [web] | from yaml | get services.web)
	assert equal ($runtime | columns) [build] "the run-time-only keys are gone"
	# the closure is transitive
	let chain = ({services: {web: {build: {context: .}, depends_on: [mid]}, mid: {build: {context: ., additional_contexts: {x: "service:leaf"}}}, leaf: {build: {context: .}}, ci: $ci}} | to yaml)
	assert equal ($chain | tenant build-closure [web] | from yaml | get services | columns | sort) [leaf mid web] "web, what it waits for and what that builds from"
}

def test_a_tenants_build_keys_that_reach_past_its_context_are_refused [] {
	print "test a tenant's compose project is refused for cache_from, cache_to, ssh, secrets, network, extra_hosts, entitlements, an inline Dockerfile and a BUILDKIT_SYNTAX argument, and for a docker-image additional context a tag can move; a digest-pinned one, a path and a service context pass (PRONTO-1945)..."
	let pinned = "docker-image://bonitao/mecha-database:0.36.1@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598"
	let svc = {|build| {services: {crud: {build: $build}}} | to yaml }
	for row in [
		{why: "cache_from", build: {context: ., cache_from: ["type=registry,ref=evil/cache"]}}
		{why: "cache_to", build: {context: ., cache_to: ["type=registry,ref=evil/cache"]}}
		{why: "ssh", build: {context: ., ssh: [default]}}
		{why: "secrets", build: {context: ., secrets: [token]}}
		{why: "network", build: {context: ., network: host}}
		{why: "extra_hosts", build: {context: ., extra_hosts: ["x:1.2.3.4"]}}
		{why: "entitlements", build: {context: ., entitlements: ["network.host"]}}
		{why: "an inline Dockerfile", build: {context: ., dockerfile_inline: "FROM x\n# syntax=evil\n"}}
		{why: "BUILDKIT_SYNTAX as a mapping", build: {context: ., args: {BUILDKIT_SYNTAX: "evil/frontend"}}}
		{why: "BUILDKIT_SYNTAX as a list", build: {context: ., args: ["BUILDKIT_SYNTAX=evil/frontend"]}}
		{why: "BUILDKIT_CACHE_MOUNT_NS as a mapping", build: {context: ., args: {BUILDKIT_CACHE_MOUNT_NS: "other"}}}
		{why: "BUILDKIT_CACHE_MOUNT_NS as a list", build: {context: ., args: ["BUILDKIT_CACHE_MOUNT_NS=other"]}}
		{why: "an x-bake extension of the build", build: {context: ., "x-bake": {"cache-from": "type=registry,ref=evil/cache"}}}
		{why: "an upper-case x- extension of the build", build: {context: ., "X-Bake": {tags: ["evil"]}}}
		{why: "a docker-image context a tag can move", build: {context: ., additional_contexts: {base: "docker-image://postgres:18"}}}
	] {
		let r = (try { do $svc $row.build | tenant check-build-keys; "admitted" } catch {|e| $e.msg })
		assert (($r != "admitted") and ($r | str contains "a tenant's build is refused before it is made")) $"($row.why): ($r)"
	}
	let ext = ({services: {crud: {build: {context: .}, "x-bake": {output: "type=registry"}}}} | to yaml)
	let r = (try { $ext | tenant check-build-keys; "admitted" } catch {|e| $e.msg })
	assert (($r != "admitted") and ($r | str contains "extension key")) $"a service-level x-bake: ($r)"
	for row in [
		{why: "a digest-pinned docker-image context", build: {context: ., additional_contexts: {base: $pinned}}}
		{why: "a service context", build: {context: ., additional_contexts: {base: "service:other"}}}
		{why: "a path context", build: {context: ., additional_contexts: {base: "./sub"}}}
		{why: "ordinary build arguments", build: {context: ., args: {NODE_ENV: production}}}
		{why: "no build", build: null}
	] {
		let r = (try { do $svc $row.build | tenant check-build-keys; "admitted" } catch {|e| $e.msg })
		assert equal $r "admitted" $"($row.why): ($r)"
	}
}

def test_a_tenants_cluster_keeps_the_engines_own_tuning_and_the_bases_uid [] {
	print "test a tenant's Cluster with the engine's own #Tune fields (multi-instance: primaryUpdateStrategy, primaryUpdateMethod, enablePDB) and the base's uid 999 passes, and a database login that is a member of postgres or a file or program role is a violation..."
	let ns = $tenant_ns
	let approved = "127.0.0.1:5000/($ns)/game-database-base:18@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598"
	let cluster = $"{apiVersion: \"postgresql.cnpg.io/v1\", kind: \"Cluster\", metadata: {name: \"game-db\", namespace: \"($ns)\"}, spec: {imageName: \"127.0.0.1:5000/($ns)/game-database-base:18@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598\", instances: 3, primaryUpdateStrategy: \"unsupervised\", primaryUpdateMethod: \"switchover\", enablePDB: false, enableSuperuserAccess: false, postgresUID: 999, postgresGID: 999}}"
	let w = (tenant-world)
	let body = $"use ($engine_dir | path join tenant.nu); tenant check-objects [($cluster)] {namespace: ($ns), name: game} [postgresql.cnpg.io/v1/Cluster]"
	let r = (in-world $w -c $body)
	assert equal $r.exit_code 0 $"the engine's own Cluster tuning was refused: ($r.stderr)"
	# a Cluster that leaves the superuser on, names a superuserSecret, or tunes with a parameter that runs a program is a violation as written…
	for row in [
		{why: "the superuser left on", from: "enableSuperuserAccess: false", to: "enableSuperuserAccess: true", says: "does not set enableSuperuserAccess: false"}
		{why: "no word on the superuser", from: "enableSuperuserAccess: false, ", to: "", says: "does not set enableSuperuserAccess: false"}
		{why: "a superuserSecret", from: "enableSuperuserAccess: false", to: "enableSuperuserAccess: false, superuserSecret: {name: x}", says: "sets superuserSecret"}
		{why: "an archive_command", from: "instances: 3", to: "instances: 3, postgresql: {parameters: {archive_command: \"x\"}}", says: "sets the Postgres parameter archive_command"}
		{why: "a bare shared_buffers, which Postgres reads in 8 kB blocks (4194304 is 32 GB)", from: "instances: 3", to: "instances: 3, postgresql: {parameters: {shared_buffers: \"4194304\"}}", says: "sets shared_buffers to 4194304, outside what a tenant's database may have"}
		{why: "a bare max_wal_size, which Postgres reads in MB", from: "instances: 3", to: "instances: 3, postgresql: {parameters: {max_wal_size: \"8388608\"}}", says: "sets max_wal_size to 8388608, outside what a tenant's database may have"}
		{why: "a value past its bound", from: "instances: 3", to: "instances: 3, postgresql: {parameters: {work_mem: \"2GB\"}}", says: "sets work_mem to 2GB, outside what a tenant's database may have"}
	] {
		let bad = ($body | str replace $row.from $row.to)
		assert ($bad != $body) $"($row.why): the case did not change the Cluster"
		let rr = (in-world $w -c $bad)
		assert ($rr.exit_code != 0) $"($row.why): was not refused"
		assert (has $rr.stderr $row.says) $"($row.why): ($rr.stderr)"
	}
	# …and tuning within its bounds passes
	let tuned = ($body | str replace "instances: 3" "instances: 3, postgresql: {parameters: {max_connections: \"200\", shared_buffers: \"512MB\", effective_cache_size: \"4 GB\", max_wal_size: \"2048\", wal_buffers: \"2048\", work_mem: \"16MB\", statement_timeout: \"30s\", wal_level: \"logical\", fsync: \"on\"}}")
	let ok = (in-world $w -c $tuned)
	assert equal $ok.exit_code 0 $"tuning within its bounds was refused: ($ok.stderr)"
	# harden-objects says what upstream's Cluster leaves on: the superuser and its secret
	let hard = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant harden-objects [{kind: Cluster, spec: {enableSuperuserAccess: true, superuserSecret: {name: x}, instances: 1}}] | to json --raw")
	assert equal $hard.exit_code 0 $hard.stderr
	assert equal ($hard.stdout | from json | get 0.spec) {enableSuperuserAccess: false, instances: 1, postgresUID: 999, postgresGID: 999}
	rm -rf $w.dir
}

def test_a_tenants_database_image_is_put_back_only_where_the_engine_approves_it [] {
	print "test a failed wait-primary puts back only an image of the engine's approved base, never one a live Cluster names..."
	let ns = $tenant_ns
	let approved = $"127.0.0.1:5000/($ns)/game-database-base:18@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598"
	let w = (tenant-world)
	for row in [
		{image: $approved, want: "true"}
		{image: $"127.0.0.1:5000/($ns)/game-database:17@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", want: "false"}
		{image: $"127.0.0.1:5000/($ns)/other-database-base:18@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598", want: "false"}
		{image: "evil/postgres:latest", want: "false"}
	] {
		let r = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant approved-cluster-image '($row.image)' {namespace: ($ns), name: game}")
		assert equal ($r.stdout | str trim) $row.want $"($row.image): ($r.stderr)"
	}
	let none = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant approved-cluster-image null {namespace: ($ns), name: game}")
	assert equal ($none.stdout | str trim) "false"
	rm -rf $w.dir
}

def test_a_tenants_externalsecret_reads_no_store [] {
	print "test a tenant's ExternalSecret that names a store (a ClusterSecretStore, a SecretStore, data, extract, find or a sourceRef store) is refused as tests/externalsecret says, and a Password generator's value, upstream's db-postgres shape included, passes (PRONTO-2146)..."
	let w = (tenant-world)
	let cases = (test-data '(#Cases & {ns: "ns"})' --external)
	assert equal $cases.exit_code 0 $cases.stderr
	let cases = ($cases.stdout | from json)
	let kinds = "[external-secrets.io/v1beta1/ExternalSecret]"
	assert (($cases.refused | columns | length) >= 5) "the cases of tests/externalsecret were not read"
	for name in ($cases.refused | columns) {
		let c = ($cases.refused | get $name)
		let r = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-objects [($c.object | to nuon)] {namespace: ns, name: app} ($kinds)")
		assert ($r.exit_code != 0) $"an ExternalSecret that ($name) was not refused"
		for says in $c.says { assert (has $r.stderr $says) $"($name): ($says) is not in ($r.stderr)" }
	}
	for name in ($cases.allowed | columns) {
		let c = ($cases.allowed | get $name)
		let r = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-objects [($c.object | to nuon)] {namespace: ns, name: app} ($kinds)")
		assert equal $r.exit_code 0 $"an ExternalSecret that ($name) was refused: ($r.stderr)"
	}
	# PRONTO-2147: a tenant's Password generator, upstream's shape only
	let gkinds = "[generators.external-secrets.io/v1alpha1/Password]"
	for name in ($cases.generators.refused | columns) {
		let c = ($cases.generators.refused | get $name)
		let r = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-objects [($c.object | to nuon)] {namespace: ns, name: app} ($gkinds)")
		assert ($r.exit_code != 0) $"a Password generator that ($name) was not refused"
		for says in $c.says { assert (has $r.stderr $says) $"($name): ($says) is not in ($r.stderr)" }
	}
	for name in ($cases.generators.allowed | columns) {
		let c = ($cases.generators.allowed | get $name)
		let r = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-objects [($c.object | to nuon)] {namespace: ns, name: app} ($gkinds)")
		assert equal $r.exit_code 0 $"a Password generator that ($name) was refused: ($r.stderr)"
	}
	# PRONTO-2147: a legacy Cluster's superuserSecret is a name only a live read gives (live_secrets): an ExternalSecret of that name is refused, as its own Owner too
	let legacy = '{apiVersion: external-secrets.io/v1beta1, kind: ExternalSecret, metadata: {name: legacy-su, namespace: ns}, spec: {target: {creationPolicy: Owner}}}'
	let r = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-objects [($legacy)] {namespace: ns, name: app} ($kinds) [] [legacy-su]")
	assert ($r.exit_code != 0) "an ExternalSecret named as a live superuserSecret was not refused"
	assert (has $r.stderr "writes a Secret that holds a database's superuser password") $r.stderr
	let r = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-objects [($legacy)] {namespace: ns, name: app} ($kinds) [] []")
	assert equal $r.exit_code 0 $"the same ExternalSecret, with no live superuserSecret of that name, was refused: ($r.stderr)"
	rm -rf $w.dir
}

def test_a_tenants_objects_hand_their_life_to_no_one_and_hold_no_reserved_name [] {
	print "test a tenant's objects that set ownerReferences or finalizers, or are the publisher's account, the release's record or the root CA bundle (or seed a ConfigMap of those names), are refused..."
	let w = (tenant-world)
	let cases = [
		{obj: '{apiVersion: v1, kind: ConfigMap, metadata: {name: x, namespace: ns, ownerReferences: [{apiVersion: v1, kind: ServiceAccount, name: publisher, uid: "0"}]}}', says: "ConfigMap/x sets metadata.ownerReferences, which a tenant's release leaves to the engine"}
		{obj: '{apiVersion: v1, kind: ConfigMap, metadata: {name: x, namespace: ns, finalizers: [example.com/hold]}}', says: "ConfigMap/x sets metadata.finalizers"}
		{obj: '{apiVersion: apps/v1, kind: Deployment, metadata: {name: d, namespace: ns}, spec: {template: {metadata: {finalizers: [example.com/hold]}, spec: {containers: [{name: c, image: "127.0.0.1:5000/ns/x@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", securityContext: {allowPrivilegeEscalation: false}}]}}}}', says: "Deployment/d sets spec.template.metadata.finalizers"}
		{obj: '{apiVersion: batch/v1, kind: CronJob, metadata: {name: j, namespace: ns}, spec: {jobTemplate: {spec: {template: {metadata: {finalizers: [example.com/hold]}}}}}}', says: "CronJob/j sets spec.jobTemplate.spec.template.metadata.finalizers"}
		{obj: '{apiVersion: external-secrets.io/v1, kind: ExternalSecret, metadata: {name: e, namespace: ns}, spec: {target: {template: {metadata: {finalizers: [example.com/hold]}}}}}', says: "ExternalSecret/e sets spec.target.template.metadata.finalizers"}
		{obj: '{apiVersion: external-secrets.io/v1, kind: ExternalSecret, metadata: {name: e, namespace: ns}, spec: {target: {manifest: {apiVersion: v1, kind: Secret}}}}', says: "ExternalSecret/e sets spec.target.manifest"}
		{obj: '{apiVersion: external-secrets.io/v1, kind: ExternalSecret, metadata: {name: e, namespace: ns}, spec: "x"}', says: "ExternalSecret/e has a spec that is no object"}
		{obj: '{apiVersion: external-secrets.io/v1, kind: ExternalSecret, metadata: {name: e, namespace: ns}, spec: {dataFrom: ["x"]}}', says: "ExternalSecret/e spec.dataFrom[0] is no object"}
		{obj: '{apiVersion: v1, kind: ConfigMap, metadata: {name: "--kubeconfig=/tmp/x", namespace: ns}}', says: "is not named as a Kubernetes resource is"}
		{obj: '{apiVersion: postgresql.cnpg.io/v1, kind: Cluster, metadata: {name: c, namespace: ns}, spec: {imageName: "127.0.0.1:5000/ns/db:17"}}', says: "Cluster/c runs 127.0.0.1:5000/ns/db:17, not the approved database base"}
		{obj: '{apiVersion: apps/v1, kind: Deployment, metadata: {name: d, namespace: ns}, spec: {template: {spec: {serviceAccountName: game-db, containers: [{name: c, image: "127.0.0.1:5000/ns/x@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", securityContext: {allowPrivilegeEscalation: false}}]}}}}', says: "Deployment/d runs as the service account game-db, which a database's cluster owns"}
		{obj: '{apiVersion: apps/v1, kind: Deployment, metadata: {name: d, namespace: ns}, spec: {template: {metadata: {labels: {"cnpg.io/cluster": game-db}}, spec: {containers: [{name: c, image: "127.0.0.1:5000/ns/x@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", securityContext: {allowPrivilegeEscalation: false}}]}}}}', says: "Deployment/d carries a label under cnpg.io/, which marks a database's own pods"}
		{obj: '{apiVersion: postgresql.cnpg.io/v1, kind: Cluster, metadata: {name: store, namespace: ns}, spec: {imageName: "127.0.0.1:5000/ns/db:17@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}', says: "Cluster/store is not named game-db: a tenant's database is the release's own"}
		{obj: '{apiVersion: postgresql.cnpg.io/v1, kind: Cluster, metadata: {name: store, namespace: ns}, spec: {imageName: "127.0.0.1:5000/ns/db:17@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}, {apiVersion: apps/v1, kind: Deployment, metadata: {name: d, namespace: ns}, spec: {template: {spec: {serviceAccountName: store, containers: [{name: c, image: "127.0.0.1:5000/ns/x@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", securityContext: {allowPrivilegeEscalation: false}}]}}}}', says: "Deployment/d runs as the service account store, which a database's cluster owns"}
		{obj: '{apiVersion: batch/v1, kind: Job, metadata: {name: j, namespace: ns}, spec: {template: {spec: {serviceAccount: game-db, containers: [{name: c, image: "127.0.0.1:5000/ns/x@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", securityContext: {allowPrivilegeEscalation: false}}]}}}}', says: "Job/j runs as the service account game-db, which a database's cluster owns"}
		{obj: '{apiVersion: batch/v1, kind: Job, metadata: {name: j, namespace: ns}, spec: {template: {metadata: {labels: {"cnpg.io/instanceRole": primary}}, spec: {containers: [{name: c, image: "127.0.0.1:5000/ns/x@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", securityContext: {allowPrivilegeEscalation: false}}]}}}}', says: "Job/j carries a label under cnpg.io/, which marks a database's own pods"}
		{obj: '{apiVersion: v1, kind: ServiceAccount, metadata: {name: publisher, namespace: ns}}', says: "ServiceAccount/publisher is an object the provisioner or the engine owns"}
		{obj: '{apiVersion: v1, kind: ConfigMap, metadata: {name: pronto-release, namespace: ns}, immutable: true}', says: "ConfigMap/pronto-release is an object the provisioner or the engine owns"}
		{obj: '{apiVersion: v1, kind: ConfigMap, metadata: {name: kube-root-ca.crt, namespace: ns}}', says: "ConfigMap/kube-root-ca.crt is an object the provisioner or the engine owns"}
	]
	for c in $cases {
		let body = $"use ($engine_dir | path join tenant.nu); tenant check-objects [($c.obj)] {namespace: ns, name: game} [v1/ConfigMap v1/ServiceAccount apps/v1/Deployment batch/v1/Job batch/v1/CronJob external-secrets.io/v1/ExternalSecret postgresql.cnpg.io/v1/Cluster]"
		let r = (in-world $w -c $body)
		assert ($r.exit_code != 0) $"($c.obj) was not refused"
		assert (has $r.stderr $c.says) $"($c.obj): ($r.stderr)"
	}
	# a plain object of the same kinds passes
	let ok = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-objects [{apiVersion: v1, kind: ConfigMap, metadata: {name: x, namespace: ns}}] {namespace: ns} [v1/ConfigMap]")
	assert equal $ok.exit_code 0 $ok.stderr
	# a service's seed may not make the release's record
	let seed = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-seeds [{name: pronto-release, path: p, file: f}]")
	assert ($seed.exit_code != 0) "a seed named pronto-release was not refused"
	assert (has $seed.stderr "seed the ConfigMap pronto-release, which the provisioner or the engine owns") $seed.stderr
	rm -rf $w.dir
}

def test_a_tenants_secret_and_seed_names_are_resource_names_never_options [] {
	print "test a Secret or seed name in a tenant's Node that kubectl would parse as an option (a --kubeconfig names a credential plugin it runs) is refused before any kubectl call..."
	let w = (tenant-world)
	for node in ['{services: {a: {secrets: {K: "--kubeconfig=/tmp/x"}}}}' '{services: {a: {secrets: {K: "-n"}}}}' '{services: {a: {seed: {"--all": "f"}}}}' '{services: {a: {secrets: {K: "Upper"}}}}'] {
		let r = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-names ($node)")
		assert ($r.exit_code != 0) $"($node) was not refused"
		assert (has $r.stderr "not Kubernetes resource names") $"($node): ($r.stderr)"
	}
	let ok = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-names {services: {a: {secrets: {K: game-auth-secrets}, seed: {game-flags: f}}}}")
	assert equal $ok.exit_code 0 $ok.stderr
	rm -rf $w.dir
}

def test_a_tenants_own_vendored_engine_does_not_copy_the_schema_onto_itself [] {
	print "test an app that runs its own vendored engine (one real file) passes the schema check, and a node or node/schema folder that is a link is refused..."
	let w = (tenant-world)
	let vendored = ($w.dir | path join vendored)
	mkdir ($vendored | path join node)
	let modules = (view files | get filename | where {|p| ($p | path expand --no-symlink | path dirname) == $engine_dir })
	^cp -RL ($engine_dir | path join schema) ...$modules ($vendored | path join node)
	let same = (in-world $w -c $"use ($vendored | path join node tenant.nu); tenant check-engine-copy '($vendored)'")
	assert equal $same.exit_code 0 $"($same.stdout)\n($same.stderr)"
	# a linked `node` leads the replacement into another checkout
	let other = ($w.dir | path join other)
	mkdir ($other | path join schema)
	^cp ($engine_dir | path join schema node.cue) ($other | path join schema node.cue)
	let app = ($w.app)
	^mv ($app | path join node) ($w.dir | path join node.moved)
	^ln -s $other ($app | path join node)
	let linked = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-engine-copy '($app)'")
	assert ($linked.exit_code != 0) "a linked node folder was not refused"
	assert (has $linked.stderr "the app's node is a symlink, not a folder") $linked.stderr
	rm -f ($app | path join node)
	^mv ($w.dir | path join node.moved) ($app | path join node)
	rm -rf ($app | path join node schema)
	^ln -s ($other | path join schema) ($app | path join node schema)
	let schema = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-engine-copy '($app)'")
	assert ($schema.exit_code != 0) "a linked node/schema folder was not refused"
	assert (has $schema.stderr "the app's node/schema is a symlink, not a folder") $schema.stderr
	rm -rf $w.dir
}

def test_a_tenants_env_link_is_refused_and_never_opened [] {
	print "test a tenant's .env that is a link is refused as a link and its target is never read..."
	let w = (tenant-world)
	"COMPOSE_FILE=/etc/passwd\n" | save -f ($w.dir | path join target.env)
	^ln -s ($w.dir | path join target.env) ($w.app | path join .env)
	let r = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-compose-sources '($w.app)'")
	assert ($r.exit_code != 0) "a linked .env was not refused"
	assert (has $r.stderr ".env is a symlink, not a regular file") $r.stderr
	assert (not (has $r.stderr "COMPOSE_")) $"the link's target was read: ($r.stderr)"
	rm -rf $w.dir
}

def test_a_tenants_registry_is_the_nodes_and_no_other [] {
	print "test a tenant's Node that names another registry (host, port or namespace, each alone) is refused by check-pins, which reads the node's from the engine's schema and not from the Node (tests/tenant.cue tenantRegistryPins)..."
	let r = (test-data tenantRegistryPins)
	assert equal $r.exit_code 0 $r.stderr
	let rows = ($r.stdout | from json | transpose name spec)
	assert (($rows | where spec.refused | length) >= 3) "the rows of tenantRegistryPins were not read"
	assert (($rows | where not spec.refused | length) >= 1) "tenantRegistryPins holds no registry that passes"
	let w = (tenant-world)
	for row in $rows {
		let node = {tenant: {buildkit: "tcp://buildkitd.pronto-buildkit-tenants.svc:1234"}, build: {registry: $row.spec.registry}}
		let c = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-pins ($node | to nuon)")
		if $row.spec.refused {
			assert ($c.exit_code != 0) $"($row.name): the registry was not refused"
			assert (has $c.stderr "a tenant's registry is the node's") $"($row.name): ($c.stderr)"
		} else {
			assert equal $c.exit_code 0 $"($row.name): refused: ($c.stderr)"
		}
	}
	rm -rf $w.dir
}

def test_a_tenants_images_are_under_the_nodes_registry_and_no_other [] {
	print "test a tenant's Deployment and Cluster whose image has the right namespace under another registry host or port are refused, the node's own passes: check-objects and approved-cluster-image read the node's registry from the engine's schema (tests/tenant.cue tenantImagePrefixes)..."
	let r = (test-data tenantImagePrefixes)
	assert equal $r.exit_code 0 $r.stderr
	let rows = ($r.stdout | from json | transpose name spec)
	assert (($rows | where spec.ok | length) == 1 and ($rows | where not spec.ok | length) >= 4) "the rows of tenantImagePrefixes were not read"
	let w = (tenant-world)
	let digest = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	let base = "sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598"
	let safe = '{allowPrivilegeEscalation: false}'
	for row in $rows {
		let deploy = $"{apiVersion: apps/v1, kind: Deployment, metadata: {name: app-crud, namespace: ns}, spec: {template: {spec: {containers: [{name: crud, image: \"($row.spec.prefix)/app-crud:release@($digest)\", securityContext: ($safe)}]}}}}"
		let c = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-objects [($deploy)] {namespace: ns, name: app} [apps/v1/Deployment]")
		let image = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant approved-cluster-image '($row.spec.prefix)/app-database-base:18@($base)' {namespace: ns, name: app}")
		if $row.spec.ok {
			assert equal $c.exit_code 0 $"($row.name): check-objects refused: ($c.stderr)"
			assert equal ($image.stdout | str trim) "true" $"($row.name): approved-cluster-image: ($image.stderr)"
		} else {
			assert ($c.exit_code != 0) $"($row.name): check-objects did not refuse the Deployment"
			assert (has $c.stderr "not an image under") $"($row.name): ($c.stderr)"
			assert equal ($image.stdout | str trim) "false" $"($row.name): approved-cluster-image approved it: ($image.stderr)"
		}
	}
	rm -rf $w.dir
}
