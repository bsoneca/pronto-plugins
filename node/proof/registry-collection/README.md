# The node registry's collection, proved on a local registry

What the engine's registry clean-up does to a multi-part image (an index whose children carry no tag of their own), and whether the
`--delete-untagged` collection and the per-repository prune that replaces it keep every part of every image a tag reaches. The proof runs the
engine's own collection script (`registry.nu`, `gc-script`) and its whole `prune` against a real registry on a folder of its own, restarts the
registry (so its descriptor cache cannot answer for a blob that is gone), then reads every kept manifest back **by digest** and hashes each
child manifest, config and layer to the digest it was asked by. It also compares every tag with the digest it should name. It touches no server.

The repository names are made up (`alpha-database-base`, `beta-database-base`, `gamma-database-base`, `alpha-auth`, `oci-database-base`,
`named-app`, `a-early-twin`); they only have to sort in a known order, since the collection visits repositories in sorted order.

## What it needs

- `bin/registry`: distribution v3.0.0, `GOBIN=$PWD/bin go install github.com/distribution/distribution/v3/cmd/registry@v3.0.0` (Go 1.23 or later).
  Control `bin-v2/registry`: distribution v2.8.3, built from its source with `GO111MODULE=off` in a GOPATH, since that release has no go.mod.
- `rootfs-amd64.tar`, `rootfs-arm64.tar` (or a folder named by `PROOF_ROOTFS`): a small image's root filesystem for each platform, so the pushed
  images can be run (for example `crane export --platform linux/<arch> busybox:1.36.1 rootfs-<arch>.tar`).
- `deno`, `nu` (the engine's nushell, `NU`), and `PROOF_PORT` (default 15059; the next port is used by the registry's debug server). The port must be
  free: the script refuses to start when it is not. Whatever answers on the port must also carry this run's header (`X-Proof-Run`, a random value written into
  the registry's config): it is checked at every start, before the seed, before the read back and after it, so a registry that took the port after the check
  is refused and never written to. An unknown scenario name, flag or `PROOF_DAMAGE` is refused.
- For the container part: colima, docker, and `PROOF_IMAGE`, a registry image pinned by digest.

```sh
deno run -A proof.ts <scenario> [--keep]
```

## Scenarios

The seed is made through the registry's API only, except the revision link with no blob, which the script **writes to disk** (a link file with no blob
behind it, as a push that died can leave): Docker manifest lists over Docker v2 images (the shape of a Postgres base image), the same index in three
repositories, one index tagged by its `keep-` tag alone, one that is untagged in a second repository, an untagged index next to a kept one that shares a
layer with it, plain untagged images (Docker and OCI), an OCI index with an attestation child, and an app whose current image and older image are kept
by `keep-` tags.

| scenario | what it runs | what it shows (and what makes it fail) |
| --- | --- | --- |
| `main` | the engine's collection with `--delete-untagged` put back, on distribution v3.0.0 | every manifest, config and layer a tag reaches reads back by digest; every untagged part is gone; every tag the seed wrote is where it was; the link with no blob stays and answers 404 (checked, not only logged) |
| `brokentag` | the same, the link with no blob also tagged | the same conditions as `main` |
| `control-untag` | the same, after a tagged OCI index loses its tags | the failures are exactly the four manifests the seed keeps for it (the index, its two children, its attestation), each by repository and digest, all 404; the collection ends well and the untagged parts are gone |
| `control-blob` | the same, then one layer of a kept child is deleted from disk | the failures are exactly that layer's digest in each of the three repositories whose `:18` index reaches it, all 404 |
| `control-v2` | the same flag on distribution v2.8.3 | the failures are exactly the 14 manifests the seed keeps that no tag reaches directly, each by repository and digest, all 404: 11 children of tagged indexes, and the untagged twin in one repository with its two children; none on a config or layer |
| `twin-early` | the same flag, with an untagged twin of a kept index and of a kept image in a repository that sorts before the repositories that tag them | the failures are exactly the eight blobs (config and layers, each once) of the twin repository's three images, each by repository and digest, all 404 there and nowhere else, while their manifests still answer 200. A scratch run showed that `crane copy` and `crane push` of the same image into that repository do not repair it; that is not part of the scenario |
| `prune` | the engine's whole `prune` (keep tags, stale keep tags, the delete by digest of every revision no tag of its repository reaches, the collection without the flag), against the real registry, with the fake kubectl naming an index, a child manifest and an image by digest | everything named reads back after the collection; the early twin and every untagged part are gone; the tags are exactly the expected map (a stale `keep-` tag that shares its digest with a kept `18` is deleted, `18` stays). Every delete by digest, read from the registry's access log, answers 202 except two 404s: the engine's test delete of a digest no repository has (how it asks whether deletes are enabled) and the revision link with no blob; the 202s are exactly the untagged parts of the seed |

Every scenario also fails unless the registry's own output carries its summary line (`N blobs marked, M blobs and K manifests eligible for deletion`): an
exit 0 with no word from the registry is not a collection that ran. For `prune`, the registry's output is kept in `<scenario>-gc.log` (the engine does not
print it). The `prune` scenario runs the engine's script through the engine's fake kubectl; the `gc_real` branch of `node/engine/fixtures/fake-kubectl`
(a state file naming a folder with this proof's `registry`) belongs to this proof, and without it the fake kubectl answers for a collection that never ran.

`PROOF_DAMAGE=layer` (a layer of the current image is deleted from disk after the collection) or `PROOF_DAMAGE=tag` (the tag `release` is deleted from
disk) damages a run on purpose: every scenario must then fail. It is how the checks are tried. An unknown scenario name does not pass: it is refused with exit 2.

`container-phase.sh` runs `main`, `twin-early` and `prune` with the registry process taken from `PROOF_IMAGE`, inside a colima profile made for the run
(`proof-<time>-<pid>`, or `PROOF_PROFILE_PREFIX` in place of `proof`). It takes an atomic `mkdir` lock on the port and on the profile (a second run on the
same port refuses at once), refuses when `colima list` fails, when a docker context `colima-<profile>` exists, or when the saved current context is one of this proof's own (any `colima-proof*`, the message says it looks like one of this proof's own), and deletes the profile, with its data, only once it has started it, in a process group of its own, then reads `colima list` and ends non-zero
when the profile is still there or the list cannot be read. In `main` and `twin-early` the engine's collection script runs inside the image (its shell and its `registry`); in `prune` only the `registry`
binary runs in the image, and the engine's script, the fake kubectl and `nu` run on the host. `deno` runs on the host throughout, and the
registry's storage is a folder of the run mounted into the image. After `main` and after `prune` it pulls every index the seed keeps (the untagged twin of
another repository's index among them) by digest and runs it for linux/amd64 and linux/arm64 (`docker-run.sh`). It exits non-zero when any step fails,
`docker info`, the image pull and `--version` included, and removes only its own run folder, container, locks and profile. slot.ts sends TERM to its direct command and waits up to 120 seconds before it gives up on it; KILL, about 5 seconds after, comes only for what is left once that command has exited. Make this script slot's direct command (`slot.ts … -- sh container-phase.sh`) so that it gets the TERM and cleans up. A killed run can leave its machine and its locks (under `$TMPDIR/proof-registry-locks`) behind: check `colima list` for a profile `proof-*` (or your `PROOF_PROFILE_PREFIX`), delete it by hand, and remove the lock folders of that profile and port. Each run writes its logs to
`out/<profile>`. `PROOF_PORT` names the port everywhere.

## Why the flag is not used

`--delete-untagged` on distribution v3 keeps the untagged children of a tagged index (`unmarkReferencedManifest`; v2.8.x has no such step). But it
works out each repository's layer links to remove while it visits that repository, from what is marked so far, and removes them at the end without
looking again. A revision that no tag of repository A reaches, and that another repository marks, survives in A; if A is visited first its layer
links are gone (`twin-early`). The engine's prune deletes by digest, repository by repository, what no tag of the repository reaches, and then collects
without the flag, which marks every revision left at its own repository's visit.
