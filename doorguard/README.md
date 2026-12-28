# doorguard

No public prefix of an app's door reaches a Dapr API path of the door's sidecar (PRONTO-1307).
The door's `/crud`, `/img`, `/blobs` and `/electric` handlers strip their prefix and proxy the rest
to daprd with a `dapr-app-id`, so `/img/v1.0/metadata` is a method of an app that may not run
(a 500 from Dapr). The guard answers 404 for `/<prefix>/v1.0…` and `/<prefix>/v1.0-alpha1…` first, whatever the
case: Caddy's `handle /crud/*` matcher and its `strip_prefix` ignore case while Go's regexp does not, so the
pattern is `(?i)^/(crud|img|blobs|electric)/v1\.0(-alpha1)?(/|$)` (`/CRUD/v1.0/metadata` once missed a
case-sensitive one and reached daprd as `/v1.0/metadata`, PRONTO-916).

The prefixes are one list, `PREFIXES` in `guard.ts`, which builds the pattern; a case in `guard_test.ts` reads this
README, `node/engine/push.nu` and the node release's probes against it. The guard answers `respond "doorguard" 404`
(PRONTO-1462), a body a probe tells from PostgREST's `PGRST125` (JSON) or a proxied 404. An app takes it when its doorguard pin moves
(`bin/pronto-doorguard`, then `generate`); until then its door answers an empty 404, and the node release's door check accepts
either body, so a release never fails on a door that still has the older guard.

## No dot segment (PRONTO-1521)

The door refuses paths with dot segments, encoded or not: the block's second handle answers the door's own 404
(`respond "doorguard" 404`) to a request whose path as sent has a `.` or `..` segment, written plainly or encoded (`%2e`, `%2f`,
and those encoded again, to any depth, in their `%` and in their letters and digits), and a segment that a `?` or `#` ends counts
too. Names such as `a..b` or `.well-known`, a `..` in the query string, a double slash and
every other encoded character answer as before.

An app takes the rule when its doorguard pin moves (`bin/pronto-doorguard`, then `generate`).

`guarded()` places the block before the first top-level `handle` of the `(app)` snippet. It reads text, so it cannot see a proxying
directive above that handle in another form; `guard_test.ts` asks `caddy adapt` instead, for a door of the generated shape.

## The bind (PRONTO-669)

The same step puts `bind {$PRONTO_DOOR_BIND:127.0.0.1 [::1]}` as the first line of every site block (`:{$PORT:8080} {`, `https://localhost:… {`,
`https://caddy:… {`), once, and fails where the Caddyfile has no site block. A door the app runs on the host (`launch`, `integrate@host`)
therefore listens on loopback, not on the LAN. A container or pod sets `PRONTO_DOOR_BIND=0.0.0.0` (a door bound to loopback is
unreachable from outside it): the app's `compose.yaml` for every door service, and the node engine for the pod. A person testing a phone on the
LAN sets `PRONTO_DOOR_BIND=0.0.0.0` by hand before `launch`. Set it to the literal `0.0.0.0`: **an empty `PRONTO_DOOR_BIND` means no
listener at all** (Caddy takes the empty value over the default), a door that never starts, not an open one. The splice drops any other
`bind` line an app carries, and fails on a site written on one line or with its brace on the next. The node release does not trust the text: it runs `caddy adapt` over the Caddyfile with `PRONTO_DOOR_BIND` unset and refuses a build where any
listener is not `127.0.0.1` or `[::1]` (an indented site, a `bind 0.0.0.0`), and any `bind` line that is not exactly the guard's.

## Adopting it

```sh
bin/pronto-doorguard <app-dir>   # writes pronto/doorguard.cue and doorguard/guard.ts
```

Then run the app's `generate` and commit the Caddyfile. The step (`doorguard-route`, priority 5,
after pronto's writer and the API's route) splices a `# doorguard:begin` … `# doorguard:end` block
before the first top-level `handle` of docker/Caddyfile's `(app)` snippet (and the comments above it). It is
idempotent, replaces a block whose content differs (an older, case-sensitive guard an adopter carries is
rewritten by the next `generate`, after `bin/pronto-doorguard <app-dir>` has refreshed `doorguard/guard.ts`),
and fails where the Caddyfile has no such `handle`. It cuts only between a block's own begin and end lines (or, for a legacy block,
the marker and the `}` of its `handle @daprapi`): where one end is missing it fails naming both line numbers, and no other Caddy line is removed.

The node release (`node/engine/push.nu`) refuses to build an app whose docker/Caddyfile lacks the
block, or carries an older case-sensitive one, naming this plugin; the door check then asks `/img` and `/blobs`
(and `-alpha1`) and the upper-case spellings `/CRUD`, `/Img` and `/BLOBS`, and fails on anything but 404.

Test: `deno test --no-config --allow-read --allow-write --allow-run --allow-env doorguard/guard_test.ts` (two cases adapt the Caddyfile with `caddy` when it is on PATH: the bind, and that the guard's route runs before every prefix's proxy).
