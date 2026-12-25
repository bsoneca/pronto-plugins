#!/bin/bash
# Fetch a registered snapshot and the published PGlite files, never an image runtime.
set -euo pipefail
spec=$1
dest=$2
revision=$(jq -er .revision "$spec")
repository=$(jq -er .repository "$spec")
prefix=${repository/\//-}-$revision
paths=()
while read -r path; do paths+=("$prefix/$path"); done < <(jq -r '.app, .include[]' "$spec")
mkdir "$dest/source" "$dest/runtime"
gh api "repos/$repository/tarball/$revision" |
  tar -x -C "$dest/source" --strip-components=1 -f - "${paths[@]}"

image=$(jq -er .pglite.image "$spec")
manifest=$(jq -er .pglite.manifest "$spec")
token=$(curl -fsS --retry 3 "https://auth.docker.io/token?service=registry.docker.io&scope=repository:$image:pull" | jq -er .token)
fetch() {
  curl -fsSL --retry 3 -H "Authorization: Bearer $token" -H 'Accept: application/vnd.docker.distribution.manifest.v2+json' \
    "https://registry-1.docker.io/v2/$image/$1/sha256:$2" -o "$dest/$1"
  echo "$2  $dest/$1" | shasum -a 256 -c -
}
fetch manifests "$manifest"
jq -er '.layers[].digest | sub("^sha256:"; "")' "$dest/manifests" | while read -r digest; do
  fetch blobs "$digest"
  tar -xf "$dest/blobs" -C "$dest/runtime" --exclude .bayt
done
rm "$dest/manifests" "$dest/blobs"
