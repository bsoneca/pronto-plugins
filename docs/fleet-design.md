# RFC - Run pronto's tool verbs on a pool of runners

| Status | Author | Reviewers | Decision owner | Date |
|---|---|---|---|---|
| In review | Amp (FACTORY) | Bruno Maciel Fonseca | Bruno Maciel Fonseca | 2026-12-16 |

## Summary

An app's tool verbs (`test`, `lint`) run on a pool of self-hosted GitHub runners started from one pinned image,
while the model stays in Amp or Claude. Today every gate, test and release shares one Mac, so agents queue behind
each other. Decide whether new pronto apps get the fleet by default and which host is added next.

## Context

Every tool run of bsoneca/pronto takes cores from one Mac (bruno-mac, 18 cores, 128 GiB) through
`tests/slot.ts`'s budget of 15, of which a release reserves 8. One release rehearsal and one gate leave other
agents waiting. On 2026-12-16 three `test@fleet` requests ran at once: each of two lenovo replicas ran 9 suites
in 258 s and 262 s, while the Mac took 706 s for 10, most of it queued behind a release's `integrate@local`.
lenovo (12 cores, 62 GiB) sat mostly idle before this.

## Goals and non-goals

Goals:
- `./saytw test@fleet` in an app runs that app's `./saytw test` on a free runner and exits with its code.
- Adding capacity is one host line in CUE and one command, at no new spend.
- No job sees another job's files, and no pool host holds a GitHub or registry credential.

Non-goals:
- Moving inference. Models stay in Amp, Claude or Codex.
- Running arbitrary commands. A request names a verb of the app; it never carries a command line.
- Releases. `release@gcp` and release-cron keep their own lane and runners.
- Contabo. It runs production and is heavily loaded.
- Kubernetes. The pool behaves like a Deployment without running one.

## Design

GitHub's runner queue schedules the work. The client commits a snapshot of the working tree to a branch
`fleet/<on>/<id>`, the repository's `fleet` workflow runs the named verb on a runner labelled `pronto-tools`,
and the client prints the output and deletes the branch. A controller on the Mac keeps each host's replicas
running from one pinned image. Everything is written once in [`fleet/fleet.cue`](../fleet/fleet.cue) and driven
through sayt.

### One CUE file holds the pool; every carrier is emitted

`fleet.cue` holds the image's pins, the request policy and each setup's hosts and replicas. From it CUE emits the
Dockerfile, the repository's `fleet.yml`, each app's `<verb>@fleet` rules and `fleet/` client, and the
controller's LaunchAgent. The rules both sides follow (request, exit code, poll, replica, backoff) are pure
functions in [`fleet/plan.js`](../fleet/plan.js), with unit cases in
[`tests/unit/fleet.cue`](../tests/unit/fleet.cue).

### A request names a verb, a target and allowed variables only

`request.verbs` lists `test` (slot weight 2) and `lint` (weight 1). `request.env` admits `UNIT_ALL`,
`UNIT_SUITES` and `CUE_BUDGET`; none is a secret, because the request is committed and printed.
An app declares its runners in `#App.on` (`any` unless set); one with a suite that needs macOS, such as
`tools/flags` with `sops_pq`, is generated with `mac`. `PRONTO_FLEET_ON` overrides it for one run.
Nothing comes back into the caller's checkout but the output.

### The image is pinned by digest and built on GitHub

Ubuntu 24.04 by digest, apt packages from the dated snapshot `20261215T000000Z`, and GitHub's runner 2.338.2,
gh 2.106.0 and deno 2.9.9 each by sha256. The `fleet-image` workflow builds it on GitHub's hosted runner when a
commit is pushed as `fleet-image/<name>` and prints the digest; `image.pin` names it. `release@fleet` puts the
pinned image on every host, and idle replicas move to it. Setting up a host never installs a runner by hand.

### A replica is a fresh rootless container per job

A host is an account `pronto-tools` with no password, no sudo, its own group only and a home of mode 700,
running rootless podman (`setup@fleet`). Each job gets a new container with nothing of the host mounted and no
cache volume. CUE refuses replicas past three quarters of a host's cores and memory: lenovo runs 2 replicas of
4 CPUs and 16 GiB.

### The Mac's controller acts as the Deployment

`launch@fleet` runs as the LaunchAgent `dev.pronto.fleet` on the Mac that holds the gh login. Each pass it pulls
the image with crane (pinned in `fleet/.mise.toml`), streams it into the host's `podman load`, mints a one-job
runner registration with gh and starts any missing replica. The registration reaches the runner in its
environment, never in argv. A replica that fails within a minute backs off from 30 s to 10 min; one whose
probe fails is retried, never removed. The Mac also runs one host runner, `pronto-tools-mac-1`, for `mac`
requests.

### Everything goes through sayt

Apps call `./saytw test@fleet`. The pool's operator runs `../saytw setup@fleet`, `release@fleet`,
`launch@fleet` and `verify@fleet` from `fleet/`. No doc, script or brief calls deno, cue or crane directly.

## Cross-cutting concerns

| Concern | Impact |
|---|---|
| Security | Pool hosts hold no credential; the Mac mints one-job registrations. A request runs only the app's own rules, never a command line. A job sees only its own container. A host's runner account has no sudo. |
| Privacy / LGPD | No change. Requests carry source and test output, no customer data. |
| Observability | `verify@fleet` lists containers and GitHub's runners. The controller logs to `~/Library/Logs/dev.pronto.fleet/`. Each request prints the host that ran it. |
| Cost | No new spend: lenovo and the Mac already exist. A request uses GitHub Actions minutes on self-hosted runners only; the image build uses a hosted runner once per pin change. |

## Rollout

1. Merge [pronto-plugins#992](https://github.com/bsoneca/pronto-plugins/pull/992): the plugin, its unit cases and
   the `pronto-fleet` skill.
2. Merge [pronto#2651](https://github.com/bsoneca/pronto/pull/2651): `fleet.yml` and `tools/flags`'s fleet rules,
   with the old `tools/fleet` removed. It touches `.github/`, so it waits for the owner's yes.
3. Move the LaunchAgent to a checkout that tracks main.
4. Add the fleet to one app at a time with `bin/pronto-fleet <app-dir>`, and check its `test@fleet` on `linux`
   and `mac`.
5. Add hosts as they come free, each a line in `setups.bsoneca.hosts`.

Undo: `launchctl bootout` the `dev.pronto.fleet` agent, stop the replicas, and delete an app's `fleet/` and its
`@fleet` rules. Local `./saytw test` never depended on the fleet and keeps working.

## Alternatives

| Option | Why not |
|---|---|
| ARC runner scale sets on k3s (`runners/`) | A cluster per host costs more to set up and run than one container image; lenovo already hosts cd's runners without one. |
| A writable cache volume per replica | One job could poison the next (Codex P1). |
| Copying outputs back into the caller's checkout | A runner could write into the developer's tree (Codex P1). |
| Requests that carry a command line | Anyone who can push a branch could run anything on a host. |
| Bazel remote execution | Pronto's verbs are sayt and deno, not Bazel actions; it would mean rewriting every gate. |
| A Contabo host | It runs production and is heavily loaded. |
| A paid cloud host now | Not needed until lenovo and the Mac are saturated; needs the owner's approval. |

## Open questions

| Question | Owner | Due |
|---|---|---|
| Add the MacBook as a `mac` host when it is online, or rent a cloud host? | Bruno | TODO(author) |
| Stop Colima `pronto-release-build` to free the Mac's cores? | Bruno | TODO(author) |
| Add build verbs (`build`, `generate`) to `request.verbs`? | Bruno | TODO(author) |
| Make the fleet the default for new pronto apps? | Bruno | TODO(author) |
