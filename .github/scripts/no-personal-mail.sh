#!/bin/sh
# Fails when the repository (public) holds a personal mailbox address (gmail, googlemail, hotmail, outlook, live,
# icloud, me.com, yahoo, proton.me, protonmail), in any case: in a tracked file's content or name, or, with
# `--commits <base> <head>`, as the author or committer or in the message (Co-authored-by lines too) of a commit in
# base..head. Noreply addresses pass. It never prints an address: it names files by line or number, commits by hash.
# Any git failure (a missing or empty base or head, a broken index) fails the check, never passes it.
# The pattern is built from parts, so this file holds no address and does not match itself.
# `--self-test` shows each check fails on an address and on a git failure, and passes on a clean tree.
set -eu
local_part='[A-Za-z0-9._%+-]+'
domains='(gmail|googlemail|hotmail|outlook|live|icloud|yahoo|protonmail)\.[A-Za-z]{2,}|me\.com|proton\.me'
tail_='(\.[A-Za-z]{2})?([^A-Za-z0-9.-]|\.([^A-Za-z0-9-]|$)|$)'
re="${local_part}@(${domains})${tail_}"
re_name="${local_part}@(${domains})"   # a name may run on (an extension), so no tail

fail() { echo "$*" >&2; }

# $1: a git work tree. Names the file and line (a file whose name holds an address, only by its number).
check() {
	rc=0
	names=$(cd "$1" && git ls-files) || rc=$?
	if [ "$rc" -ne 0 ]; then fail "git ls-files failed ($rc): the check cannot tell"; return 2; fi
	rc=0
	out=$(cd "$1" && git grep -InEi -e "$re") || rc=$?
	case "$rc" in
	0) hits=$(printf '%s\n' "$out" | while IFS= read -r l; do
			f=${l%%:*}; rest=${l#*:}; n=${rest%%:*}
			if printf '%s\n' "$f" | grep -qiE "$re_name"; then echo "(a file whose name holds an address):$n"; else echo "$f:$n"; fi
		done) ;;
	1) hits= ;;
	*) fail "git grep failed ($rc): the check cannot tell"; return 2 ;;
	esac
	named=$(printf '%s\n' "$names" | grep -niE "$re_name" | cut -d: -f1 | sed 's/^/tracked file number /' || true)
	if [ -n "$hits$named" ]; then
		fail "personal mailbox address in the repository (use a role, such as \"the owner\"):"
		[ -z "$hits" ] || fail "$hits"
		[ -z "$named" ] || fail "$named" "(in its name; see git ls-files)"
		return 1
	fi
}

# $1: a git work tree; $2, $3: base and head. Names the commit, never the address.
commits() {
	[ -n "$2" ] || { fail "empty base: the check cannot tell"; return 2; }
	[ -n "$3" ] || { fail "empty head: the check cannot tell"; return 2; }
	rc=0
	(cd "$1" && git rev-parse --verify -q "$2^{commit}" >/dev/null) || rc=$?
	if [ "$rc" -ne 0 ]; then fail "base is not a commit here: the check cannot tell"; return 2; fi
	(cd "$1" && git rev-parse --verify -q "$3^{commit}" >/dev/null) || rc=$?
	if [ "$rc" -ne 0 ]; then fail "head is not a commit here: the check cannot tell"; return 2; fi
	rc=0
	shas=$(cd "$1" && git log --format='%H' "$2..$3") || rc=$?
	if [ "$rc" -ne 0 ]; then fail "git log failed ($rc): the check cannot tell"; return 2; fi
	bad=
	for s in $shas; do
		rc=0
		text=$(cd "$1" && git show -s --format='%ae%n%ce%n%B' "$s") || rc=$?
		if [ "$rc" -ne 0 ]; then fail "git show failed ($rc): the check cannot tell"; return 2; fi
		if printf '%s\n' "$text" | grep -qiE "$re"; then bad="$bad $(printf '%.8s' "$s")"; fi
	done
	if [ -n "$bad" ]; then
		fail "a commit has a personal mailbox as author, committer or in its message (the repository is public):$bad"
		fail "fix, for the whole range (it also takes over other people's commits as yours):"
		fail "  git -c user.email=<id>+<login>@users.noreply.github.com rebase --rebase-merges --exec 'git commit --amend --no-edit --reset-author' <base>"
		fail "for the last commit only: git -c user.email=<id>+<login>@users.noreply.github.com commit --amend --reset-author"
		fail "then push with --force-with-lease. Edit a Co-authored-by line or a message by hand. Do not change your git config."
		return 1
	fi
}

if [ "${1:-}" = "--commits" ]; then
	[ "$#" -eq 3 ] || { fail "usage: no-personal-mail.sh --commits <base> <head>"; exit 2; }
	commits "$(git rev-parse --show-toplevel)" "$2" "$3"
	exit $?
fi

if [ "${1:-}" = "--self-test" ]; then
	dir=$(mktemp -d)
	trap 'rm -rf "$dir"' EXIT
	cd "$dir"
	git init -q .
	git config user.email x@example.invalid
	git config user.name x
	mail() { printf '%s@%s.%s' "$1" "$2" "$3"; }   # an address built from parts, so none is written here
	expect_fail() { # a check that must fail, with the name of the case
		name=$1; shift
		if "$@" >/dev/null 2>&1; then fail "self-test: passed, should fail: $name"; exit 1; fi
	}
	expect_pass() { name=$1; shift; "$@" >/dev/null 2>&1 || { fail "self-test: failed, should pass: $name"; exit 1; }; }
	printf 'nothing personal here: owner@example.com, a noreply: 1+x@users.noreply.github.com, live.example.com\n' > clean.md
	git add . && git commit -qm clean
	base=$(git rev-parse HEAD)
	expect_pass "a clean tree" check "$dir"
	expect_pass "an empty range" commits "$dir" "$base" HEAD
	# Content, in any case, for each provider.
	for p in "someone gmail com" "Someone GMAIL COM" "a googlemail com" "a hotmail com" "a outlook com" "a live com" "a icloud com" "a me com" "a yahoo com" "a proton me" "a protonmail com" "a gmail com.br"; do
		set -- $p
		printf 'contact %s.\n' "$(mail "$1" "$2" "$3")" > leak.md
		git add leak.md
		expect_fail "content: $2.$3" check "$dir"
	done
	git rm -q -f --cached leak.md; rm leak.md
	expect_pass "no leftover" check "$dir"
	# A file whose name holds an address fails and is not printed by name.
	: > "$(mail someone gmail com).txt"; git add .
	expect_fail "a file name" check "$dir"
	if (check "$dir" 2>&1 || true) | grep -qiE "$re"; then fail "self-test: the check printed an address"; exit 1; fi
	git rm -q -f --cached ./*.txt; rm -f ./*.txt
	# Commits: author, committer, message, Co-authored-by fail; noreply passes.
	git -c user.email="$(mail someone gmail com)" commit -q --allow-empty -m personal
	expect_fail "a personal author" commits "$dir" "$base" HEAD
	git reset -q --hard "$base"
	GIT_COMMITTER_EMAIL="$(mail someone gmail com)" git -c user.email=1+x@users.noreply.github.com commit -q --allow-empty -m committer
	expect_fail "a personal committer" commits "$dir" "$base" HEAD
	git reset -q --hard "$base"
	git -c user.email=1+x@users.noreply.github.com commit -q --allow-empty -m "by Someone <$(mail someone Gmail com)>"
	expect_fail "a personal address in the message" commits "$dir" "$base" HEAD
	git reset -q --hard "$base"
	git -c user.email=1+x@users.noreply.github.com commit -q --allow-empty -m "fix" -m "Co-authored-by: Pat <$(mail pat hotmail com)>"
	expect_fail "a personal Co-authored-by" commits "$dir" "$base" HEAD
	if (commits "$dir" "$base" HEAD 2>&1 || true) | grep -qiE "$re"; then fail "self-test: the check printed an address"; exit 1; fi
	git reset -q --hard "$base"
	git -c user.email=1+x@users.noreply.github.com commit -q --allow-empty -m "ok" -m "Co-authored-by: Pat <2+pat@users.noreply.github.com>"
	expect_pass "noreply author and Co-authored-by" commits "$dir" "$base" HEAD
	# Git failures fail the check, never pass it.
	expect_fail "a missing base" commits "$dir" 0000000000000000000000000000000000000001 HEAD
	expect_fail "an empty base" commits "$dir" "" HEAD
	expect_fail "a missing head" commits "$dir" "$base" 0000000000000000000000000000000000000001
	expect_fail "an empty head" commits "$dir" "$base" ""
	printf 'garbage' > .git/index
	expect_fail "a broken index" check "$dir"
	echo "self-test: each check fails on an address and on a git failure, and passes on a clean tree"
	exit 0
fi

check "$(git rev-parse --show-toplevel)"
