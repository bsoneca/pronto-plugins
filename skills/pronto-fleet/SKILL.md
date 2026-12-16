---
name: pronto-fleet
description: "Run a pronto app's tool verbs (test, lint) on the fleet pool of GitHub runners instead of this Mac, and develop that pool: add capacity (a host or replicas), roll a new runner image, let a request name a new verb or variable, add the fleet to an app, or debug a request or a replica. Use when the user says fleet, test@fleet, the tools pool, pronto-tools runners, distributed tests or builds, add a machine or worker, or wants tool runs off the Mac."
---

# pronto-fleet

The plugin's folder is `${CLAUDE_PLUGIN_ROOT}/fleet`; its [README.md](../../fleet/README.md) is the reference,
and [docs/fleet-design.md](../../docs/fleet-design.md) records the design and the rejected alternatives.
A change that reverses one of those decisions updates that doc in the same pull request.
The model stays in the session; only an app's own verbs run on the pool, queued by GitHub as any runner job.

## Running a verb on the pool

In an app that has the fleet (`ls fleet/run.ts`): `./saytw test@fleet`, `./saytw lint@fleet`, with
`PRONTO_FLEET_ON=mac|linux|any` and only the variables `request.env` allows (`UNIT_ALL`, `UNIT_SUITES`,
`CUE_BUDGET`). It prints the host, the output and exits with the verb's code. An app without it gets it from a
pronto-plugins clone: `bin/pronto-fleet <app-dir> [mac|linux]`, then commit what it wrote.

## Changing the pool

Every fact is in `fleet/fleet.cue`, and the files that carry it are emitted from it: the Dockerfile, the repo
workflow `fleet.yml`, each app's `.say.json` rules and `fleet/` client, the LaunchAgent plist. Edit the CUE, never
an emitted file, then re-run `bin/pronto-fleet` on each app that has the fleet (in pronto: `tools/flags`).

- **Capacity.** A host is a line in `setups.<name>.hosts`; more replicas is its `replicas`. CUE refuses replicas
  past three quarters of the host's `cores` and `memoryGiB`. A new Linux host first gets `../saytw setup@fleet
  --host=<sudoer@machine>`, then `launch@fleet` (the LaunchAgent) starts its replicas on its next pass. A new
  machine that costs money, or one that runs production (Contabo), is the user's call: ask first.
- **The image.** Change its pins in `image`, commit, push that commit as `fleet-image/<short-sha>` (the
  `fleet-image` workflow builds on GitHub's runner and prints the digest), set `image.pin` to it, then
  `../saytw release@fleet` from `fleet/`. Delete the `fleet-image/*` branch after. Every pin is a digest or a
  sha256; apt packages come from the dated `aptSnapshot`, with `ca-certificates` installed first.
- **A request.** A verb is a key of `request.verbs` with its `tests/slot.ts` weight; a variable is an entry of
  `request.env`. Never let a request carry a command line or a secret: it is committed and printed.
- **The rules** both sides follow (request, exit, poll, replica, backoff) are `fleet/plan.js`, pure functions;
  their cases are `tests/unit/fleet.cue`, suite `fleet`. A rule change comes with its case.

## Invariants a change keeps

- Everything runs through sayt: `../saytw <verb>@fleet` from `fleet/`, `./saytw --script tools.nu <tool>` from
  the repo root. Never call deno, cue or crane directly, in code, docs or a brief.
- A replica is a fresh container per job with nothing of the host mounted; no cache volume, nothing copied back
  into the caller's checkout but output. Both were Codex P1s.
- A host holds no GitHub or registry credential: the controller mints each one-job registration and pulls the
  image on the Mac, and the registration reaches the runner in its environment, never argv.
- crane stays pinned in `fleet/.mise.toml` alone. A pin in the root `.mise.toml` broke ci's android-host.

## Traps already hit

- Run cue with `LC_ALL=C`: under pt_BR the budget wrapper prints `--mem 97,9` and fails.
- Never pipe a tarball through sayt's stdout; sayt writes its own lines there. `launch.ts` writes to a file and
  streams it into `podman load`.
- `launch.ts` calls `${here}../saytw` by path; the LaunchAgent's PATH has no `./saytw`.
- An app with a suite that needs macOS (`tools/flags`: `sops_pq`) is generated with `bin/pronto-fleet <app-dir> mac`;
  give `mac` again on every regeneration, or its verbs go to any runner and fail on Linux.

## Checks before a pull request

From the pronto-plugins root:

```sh
LC_ALL=C ./saytw --script tools.nu cue vet -c ./fleet
LC_ALL=C ./saytw --script tools.nu cue vet -c -t app=check -t dir=apps/check ./fleet/export
./saytw --script tools.nu mise exec -- deno lint --no-config fleet tests/unit/registry.js
./saytw --script tools.nu mise exec -- deno check --no-config fleet/launch.ts fleet/run.ts
LC_ALL=C ./saytw --script tools.nu mise exec -- deno test --no-config --allow-read --allow-write --allow-env --allow-run --allow-net tests/unit.ts -- fleet
```

Then prove it live: `../saytw verify@fleet` from `fleet/` shows every replica online, and `./saytw test@fleet` in
`tools/flags` with `PRONTO_FLEET_ON=linux` and `=mac` exits 0. Say in the pull request which host ran each.

## The live pool (bsoneca)

- Controller: LaunchAgent `dev.pronto.fleet` on bruno-mac, logs in `~/Library/Logs/dev.pronto.fleet/`. Regenerate
  its plist with the `cue export ... -e agent` line in the README, then `launchctl bootout` and `bootstrap` it.
- Mac runner: LaunchAgent `actions.runner.bsoneca-pronto.pronto-tools-mac-1`.
- lenovo: account `pronto-tools` (no sudo, rootless podman), replicas `fleet-lenovo-<n>`. Reach it with
  `ssh -o BatchMode=yes -o IdentitiesOnly=yes -i ~/.ssh/pronto-tools-pool pronto-tools@lenovo.local`.
- Colima `pronto-release-build` belongs to the release lane; stopping it needs Bruno's approval.
