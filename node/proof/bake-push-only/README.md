# The node release's bake, pushing only

`push.nu` bakes each service with `--push`. The compose files the apps generate give every service an output of `type=docker` (through
`x-bake.output: type=${BAYT_COMPOSE_OUTPUT:-docker}`), and `--push` keeps it and adds a registry output. The builder then also sends each image
back as a tar, over the same tunnel as the push, and the client loads it into the local docker. The change sets one output for each service,
`--set <service>.output=type=registry`.

This proof builds a made-up app (`app/`: two services on one dependency target, three random files of `PAYLOAD_MB` MB each) on a buildkitd and
a registry that it starts on 127.0.0.1, with the bake's own flags, four times:

| phase | outputs | stack |
| --- | --- | --- |
| `before-1` | the project's default (`docker`) and the push | new registry, new buildkitd |
| `before-2` | the same again: the control | new registry, new buildkitd |
| `after-cold` | one `registry` output for each service | new registry, new buildkitd |
| `after-warm` | the same | the layer cache `after-cold` left |

The client reaches the buildkitd through `proxy.py`, a TCP forwarder that counts the bytes each way, as the ssh tunnel does in a release.

## Run it

On a throwaway Linux machine with docker, python3 and curl (it pulls the registry and buildkit images, and fetches buildx v0.39.1 when that
is not the installed one; it contacts no other server and holds no key):

```sh
./run.sh
```

Settings, all optional: `PAYLOAD_MB` (16), `REG_PORT` (15000), `BK_PORT` (15001), `PROXY_PORT` (15002), `BUILDKIT_IMAGE`, `REGISTRY_IMAGE`.
It removes its containers and images when it ends.

## What it reports

- The bytes the client received in each phase, and whether the image was loaded into the local docker.
- For each service and phase, the digest bake's metadata file names (the one the engine reads), the manifest digest the registry serves for the tag, and the
  config and layer digests.
- The repositories the registry holds: only the two services, not the dependency target.

Exit 0 (`PASS`) when, between `before-1` and both `after-` phases, every one of those digests is equal; the metadata digest is the one the registry
serves in every phase; in each of the two `after-` phases the client received at least 0.8 times the images' compressed size less than in `before-1`; nothing is loaded locally; and only the
services were pushed. Exit 1 when one of those fails. Exit 2 when `before-1` and `before-2` differ: the build is then not reproducible on that machine
and a difference between before and after would prove nothing about the change. Exit 3 when the setup or a build fails (a missing tool, a port in use, a bake that
failed): nothing is compared.

## What it does not show

- One buildx (v0.39.1) and one buildkit (the engine's local builder's), on one platform, with a made-up app. The node's own buildkitd is another
  install, and an app's real images (their sizes, their base images, `SOURCE_DATE_EPOCH` effects on their layers) are not built here.
- The tunnel is a local socket: it counts bytes, not the time they take.
