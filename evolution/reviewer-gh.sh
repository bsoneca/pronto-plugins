#!/usr/bin/env bash
# gh, for the pinned review.sh under reviewer.sb. The runner's gh is logged in, and its list of pinned copies asks
# `gh api` about a public repository; this answers the same reads anonymously, through the proxy, and holds no token.
# `gh auth status` says no one is logged in. Anything else, or a read that fails, exits 1 and is recorded in
# $REVIEWER_GH_FAILED, so reviewer.sh refuses an input built on a missing answer.
set -uo pipefail
fail() { echo "gh (reviewer): $*" >&2; printf '%s\n' "$*" >> "${REVIEWER_GH_FAILED:?}"; exit 1; }
if [ "${1:-}" = auth ] && [ "${2:-}" = status ]; then echo 'You are not logged into any GitHub hosts.' >&2; exit 1; fi
[ "${1:-}" = api ] || fail "only gh api is answered"
shift
path='' filter='' paginate=0 accept=application/vnd.github+json
while [ $# -gt 0 ]; do
  case $1 in
    --hostname) [ "${2:-}" = github.com ] || fail "another host"; shift 2 ;;
    --paginate) paginate=1; shift ;;
    --jq | -q) [ $# -ge 2 ] || fail "a missing value"; filter=$2; shift 2 ;;
    -H) case ${2:-} in 'Accept: '*) accept=${2#Accept: } ;; *) fail "a header other than Accept" ;; esac; shift 2 ;;
    -*) fail "an option it does not answer" ;;
    *) [ -z "$path" ] || fail "two paths"; path=$1; shift ;;
  esac
done
[[ $path =~ ^/?repos/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*(\?[A-Za-z0-9._=\&-]*)?$ ]] || fail "a path that is not a repository read"
url=https://api.github.com/${path#/}
headers=$(mktemp) || fail "no temporary file"
trap 'rm -f "$headers"' EXIT
while [ -n "$url" ]; do
  body=$(curl -fsS --proto '=https' --tlsv1.2 --max-time 30 -D "$headers" -H "Accept: $accept" "$url") || fail "a read failed"
  if [ -n "$filter" ]; then jq -r "$filter" <<< "$body" || fail "the filter failed"; else printf '%s\n' "$body"; fi
  url=''
  [ "$paginate" = 0 ] || url=$(tr -d '\r' < "$headers" | sed -n 's/^[Ll]ink:.*<\([^>]*\)>; rel="next".*/\1/p')
done
