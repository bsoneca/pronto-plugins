# fleet

An app's verbs run on a pool of runners instead of the machine the agent's session runs on, while the model stays
where it is: `./saytw test@fleet` in an app runs that app's `./saytw test` on a free runner and prints its output and
exit. The queue is GitHub's, as for every runner pool: a request waits for a free runner, so several run at once on as
many runners, each under its machine's `tests/slot.ts` budget.

What the pool is is written once in [`fleet.cue`](fleet.cue): the runner image's pins (its Dockerfile is emitted from
them), what a request may ask, and each setup's hosts and replicas. [`plan.js`](plan.js) holds the rules the client
and the controller follow; their cases are [`tests/unit/fleet.cue`](../tests/unit/fleet.cue), suite `fleet`.
Why it is built this way, and what was rejected: [`docs/fleet-design.md`](../docs/fleet-design.md).

## In an app

```sh
<this repo>/bin/pronto-fleet <app-dir> [mac|linux]   # the app's <verb>@fleet rules and fleet/, the repository's fleet.yml
./saytw test@fleet                         # this app's test on its runners; PRONTO_FLEET_ON=mac|linux|any for one run
UNIT_ALL=1 ./saytw lint@fleet
```

The client ([`run.ts`](run.ts), written into the app's `fleet/` with `plan.js` and `policy.json`) snapshots the
working tree, uncommitted and untracked files included, into a commit with `.fleet/request.json`, pushes it to
`fleet/<on>/<id>`, follows the repository's `fleet` workflow, prints the host and the verb's output, deletes the
branch and exits with the verb's code. A request names a verb of `request.verbs` and nothing else, never a command
line, so a runner runs only the app's own rules; it carries only the variables of `request.env` (none a secret: the
request is committed and printed). Nothing comes back into the checkout but the output. An app with a suite that needs macOS is
generated with `mac` (`#App.on`), so its verbs always go to a Mac unless `PRONTO_FLEET_ON` overrides one run.

## The pool

Run from `fleet/`, all through sayt:

```sh
../saytw setup@fleet --host=<user@machine>   # makes a Linux host (runner/host-setup.sh, as a sudoer there)
../saytw release@fleet [--setup=bsoneca]     # puts the pinned image on every host; idle replicas move to it
../saytw launch@fleet [--setup=bsoneca]      # keeps every host's replicas running, as a Deployment would
../saytw verify@fleet [--setup=bsoneca]      # the containers, and GitHub's pronto-tools runners
```

- **The image** is built from `fleet.cue` by [`fleet-image.yml`](../.github/workflows/fleet-image.yml) on GitHub's
  hosted runner when a commit is pushed as a branch `fleet-image/<name>`: Ubuntu by digest, its packages from one dated snapshot of Ubuntu's
  archive, GitHub's runner, gh and deno by sha256. Its summary prints the digest; `image.pin` names it, and
  `release@fleet` rolls it out. Nothing installs a runner by hand on a host.
- **A host** is an account `pronto-tools` with no password, no sudo, no group but its own and a home of mode 700, with
  rootless podman from the same snapshot (`setup@fleet`). It holds no GitHub or registry credential: `launch@fleet`
  pulls the image here with crane (mise-pinned) and streams it into the host's `podman load`, and mints each
  replica's one-job registration here with gh. That is what lets a machine with release credentials host it, as
  lenovo does beside cd's `pronto-cd` runners.
- **A replica** is a fresh container per job with nothing of the host mounted, so nothing one job writes reaches the
  next. Its registration reaches the runner in its environment, never an argument. CUE holds a host's replicas to
  three quarters of its cores and memory. A replica whose probe fails is retried, never removed; one that fails
  within a minute of starting backs off from 30 s to 10 min.
- **Capacity** is a host line in `setups.<name>.hosts` and its `replicas`.

`launch@fleet` runs on the Mac that holds the gh login, as the LaunchAgent `dev.pronto.fleet`, from a checkout that
stays (one that tracks main):

```sh
LC_ALL=C ./saytw --script tools.nu cue export ./fleet/export -t home="$HOME" -t checkout="$PWD" -t path="$PATH" \
  -e agent --out text > ~/Library/LaunchAgents/dev.pronto.fleet.plist
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/dev.pronto.fleet.plist
```

## Tests

```sh
./saytw --script tools.nu cue vet -c ./fleet
./saytw --script tools.nu cue vet -c -t app=check -t dir=apps/check ./fleet/export
deno test --no-config --allow-read --allow-write --allow-env --allow-run --allow-net tests/unit.ts -- fleet
```
