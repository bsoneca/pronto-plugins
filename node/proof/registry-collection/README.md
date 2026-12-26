# The node registry's collection, proved on a local registry

What the engine's registry clean-up does to a multi-part image (an index whose children carry no tag of their own), and whether the
`--delete-untagged` collection and the per-repository prune that replaces it keep every part of every image a tag reaches. The proof runs the
engine's own collection script (`registry.nu`, `gc-script`) and its whole `prune` against a real registry on a folder of its own, restarts the
registry (so its descriptor cache cannot answer for a blob that is gone), then reads every kept manifest back **by digest** and hashes each
child manifest, config and layer to the digest it was asked by. It touches no server.

## What it needs

- `bin/registry`: distribution v3.0.0, `GOBIN=$PWD/bin go install github.com/distribution/distribution/v3/cmd/registry@v3.0.0` (Go 1.23 or later).
  Control `bin-v2/registry`: distribution v2.8.3, built from its source with `GO111MODULE=off` in a GOPATH, since that release has no go.mod.
- `rootfs-amd64.tar`, `rootfs-arm64.tar`: a small image's root filesystem for each platform (`crane export --platform linux/<arch> busybox:1.36.1
  rootfs-<arch>.tar`), so the pushed images can be run.
- `deno`, `nu` (the engine's nushell), and `PROOF_PORT` (default 15059; the next port is used by the registry's debug server).
- For the container part: colima, docker, and `PROOF_IMAGE`, the registry image (by digest) the node runs.

```sh
deno run -A proof.ts <scenario> [--keep]
```

## Scenarios

The seed is made through the registry's API only: Docker manifest lists over Docker v2 images (the shape of a Postgres base image), the same index
in three repositories, one index tagged by its `keep-` tag alone, one that is untagged in a second repository, an untagged index next to a kept one
that shares a layer with it, plain untagged images (Docker and OCI), an OCI index with an attestation child, an app whose live image and older
image are kept by `keep-` tags, and a revision link with no blob.

| scenario | what it runs | what it shows |
| --- | --- | --- |
| `main` | the engine's collection with `--delete-untagged` put back, on distribution v3.0.0 | every manifest, config and layer a tag reaches reads back by digest; every untagged part is gone; the link with no blob is not read and stays |
| `brokentag` | the same, the link with no blob also tagged | the collection finishes and keeps everything a tag reaches |
| `control-untag` | the same, after a tagged OCI index loses its tags | the read back fails on the index, its children and its attestation: the check catches a kept part that goes |
| `control-blob` | the same, then one layer of a kept child is deleted from disk | the read back fails once per repository that holds the index |
| `control-v2` | the same flag on distribution v2.8.3 | the children of every tagged index are gone: the flag is not safe on v2 |
| `twin-early` | the same flag, with an untagged twin of a kept index and of a kept image in a repository that sorts before the repositories that tag them | the twin's manifests still answer 200 while their config and layers answer 404 in that repository; pushing the same image again (`crane copy`, `crane push`) skips the existing manifest and does not repair it. The scenario passes only when the unreadable parts are in that repository and nowhere else |
| `prune` | the engine's whole `prune` (keep tags, stale keep tags, the delete by digest of every revision no tag of its repository reaches, the collection without the flag), against the real registry, with the fake kubectl naming an index, a child manifest and an image by digest | everything named reads back after the collection; the early twin and every untagged part are gone; a stale `keep-` tag that shares its digest with a kept `18` tag is deleted and the digest stays kept. Every delete by digest, read from the registry's access log, answers 202 except two 404s: the engine's test delete of a digest no repository has (how it asks whether deletes are enabled) and the revision link with no blob |

`container-phase.sh` runs `main`, `twin-early` and `prune` with the registry as the node's image (`PROOF_IMAGE`, by digest) inside a colima profile of its own
(it refuses to start if that profile exists); the engine's collection runs inside that image. After `main` and after `prune` it pulls each kept index by digest and
runs it for linux/amd64 and linux/arm64 (`docker-run.sh`). It exits non-zero when any step fails. `PROOF_PORT` names the port everywhere.

## Why the flag is not used

`--delete-untagged` on distribution v3 keeps the untagged children of a tagged index (`unmarkReferencedManifest`; v2.8.x has no such step). But it
works out each repository's layer links to remove while it visits that repository, from what is marked so far, and removes them at the end without
looking again. A revision that no tag of repository A reaches, and that another repository marks, survives in A; if A is visited first its layer
links are gone. The v3.1.5 source has the same structure. The engine's prune deletes by digest, repository by repository, what no tag of the repository reaches, and then collects without the flag, which marks every revision left at its own repository's visit.
