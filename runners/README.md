# runners

GitHub Actions runners on a cluster you run: GitHub's [Actions Runner Controller] with one runner
scale set per repository (or per organization), whose runners all build through one shared BuildKit.
Each job gets a fresh runner pod and the pod goes away afterwards. BuildKit stays, so its layer cache
is warm for the next job, and runners need no Docker daemon and no privileges of their own.

A setup is data: one field of `setups` in [`setups.cue`](setups.cue), held to `#Setup`
([`schema.cue`](schema.cue)). [`host.cue`](host.cue) renders it into a plan: the controller's
chart, BuildKit's Namespace, ConfigMap, PersistentVolumeClaim, Deployment and Service, and each scale
set's chart values. [`runners.ts`](runners.ts) applies the plan as it is, so nothing it applies is
written by hand. What an apply does, given what it finds, is [`plan.js`](plan.js)'s, held by the
cases in [`tests/unit/runners.cue`](../tests/unit/runners.cue).

A setup can instead be a **host** setup: no cluster, GitHub's own [actions/runner] on the machine
itself, each runner a launchd agent on a Mac or a systemd unit on Linux. Its jobs run on the
machine's own tools and caches, with no VM and no docker, one job at a time per runner.

[Actions Runner Controller]: https://github.com/actions/actions-runner-controller
[actions/runner]: https://github.com/actions/runner

## A setup

```cue
setups: "shop-k3s": {
	cluster: colima: profile: "arc"               // or: cluster: context: "<kubeconfig context>"
	github: {owner: "acme", kind: "user"}         // "org": a scale set without a repo serves them all
	scaleSets: "shop-arc": repo: "shop"           // runs-on: shop-arc
}
setups: "bsoneca-mac": {
	cluster: host: {}                             // this Mac: no cluster
	github: {owner: "bsoneca", kind: "user"}
	hostRunners: "pronto-mac": repo: "pronto"     // runs-on: [self-hosted, macOS, pronto-mac]
}
```

The rest have defaults:

- **cluster**: either `colima` (a k3s VM of its own, 6 CPUs, 12 GiB of memory and a 100 GiB disk by
  default), or `context`, a cluster your kubeconfig already reaches. `apply` starts nothing for a
  context.
- **github**: for a **user** account, every scale set names one `repo`. GitHub registers a personal
  account's runners per repository, never for the whole account. For an **org**, a scale set without
  a repo serves all of the organization's repositories.
- **scaleSets**: each one's `min` (0) and `max` (3) runner pods, and its `arch` (`arm64`, the
  `kubernetes.io/arch` its pods land on).
- **buildkit**: the `cache` volume (60 GiB) and what BuildKit prunes it down to, `keep` (40 GiB).
  `emulate` lists foreign platforms built under QEMU, on a `context` cluster only (a Colima setup
  builds amd64 in Cloud Build instead). binfmt is registered in the node's kernel by an
  init container before BuildKit starts, and the list is empty by default.
- **amd64**: where an amd64 image (Cloud Run's) builds. `cloud-build` builds it in Cloud Build
  (`gcloud builds submit`). `emulate` builds it under QEMU in the setup's BuildKit, which must list
  `linux/amd64` in `emulate`; Colima and host setups refuse it. `none` builds the setup's own platform
  only. The default is `cloud-build` for Colima and host setups, and on a cluster `emulate` when its
  BuildKit emulates amd64, else `none`. Every runner's jobs read it as `PRONTO_AMD64`: in the
  scale set's pod, the launchd agent or the systemd unit.
- **secret**: the Kubernetes secret's `name` (`gha-token`) and `kind`. A `pat` is a fine-grained token
  under the key `github_token`. An `app` is a GitHub App's id, installation id and private key. The
  values are never written in the setup. `apply` prints the command that creates the secret.
- **accounts** on Linux are `trusted` only: see "On Linux" below.
- **cluster: host**: the machine's `os` (`macos`, or `linux`) and `arch` (`arm64`, or `x64` on
  Linux), which pick the runner's tarball and what GitHub labels it with. `hostService` is
  `launchd` on macOS and `systemd` on Linux.
- **hostRunners** (a host setup's, instead of scaleSets): each runner's `repo`, its `labels` (its
  name by default; GitHub adds `self-hosted`, the OS (`macOS` or `Linux`) and the arch (`ARM64` or
  `X64`)), its folder `dir` under the home (`actions-runners/<name>`) and `work` under that
  (`_work`), the `path` its jobs run with (Homebrew's folders on a Mac only), and `nice` (10), the
  service's CPU priority, so jobs yield to the person's own work. The schema refuses a setup with
  both scale sets and host runners.
- **accounts**, and a host runner's `user`, `admits` and `env`: see "On a Mac" and "On Linux" below.
- **versions**: the ARC charts and the runner, BuildKit and binfmt images, each pinned by digest;
  the host runner's first download, by version, with a sha256 per platform (`osx-arm64`,
  `linux-x64`, `linux-arm64`); it updates itself afterwards.

## Use

From this repository's root:

```sh
deno run -A runners/runners.ts bsoneca-mac apply    # VM, controller, BuildKit, then the scale sets
deno run -A runners/runners.ts bsoneca-mac status   # releases and pods
deno run -A runners/runners.ts bsoneca-mac remove   # the scale sets (the VM, controller and BuildKit stay)
```

`deno run -A runners/runners.ts bsoneca-mac apply --committed` applies the plan committed in `runners/rendered/bsoneca-mac.json` instead of rendering one with the machine's own cue, mise and
nu: the file is the plan of one applier (`-t user=bruno -t home=/Users/bruno`), ci checks it is current (the export is normalized with `jq -S -f runners/rendered/normalize.jq`, since cue's field order differs between its versions: regenerate it the same way), and an owner who runs it from a root-owned clone at a known commit can then check what was installed
against that same file (pronto's `tools/cd/verify-cd-accounts.sh`). Any other user or home refuses. It starts only with `PATH=/usr/bin:/bin:/usr/sbin:/sbin` (it refuses any other), runs every program by absolute path (`GH` names gh), and every command it runs as root is `/usr/bin/sudo -n /usr/bin/env -i PATH=<system> <absolute tool> …`; start it under `/usr/bin/env -i`. `GH` must be exactly `/Library/pronto-tools/gh`, whose digest is the plan's pinned gh and whose folders are root's; and it does not run `config.sh` of a runner folder the applier owns (the registration of a runner without an account, the removal of an old registration): a runner without an account is registered by an apply without `--committed`, in a terminal window that has never run sudo (it renders with the machine's own tools and cached binaries, and asks for no password: refuse any prompt), never in the one that ran the committed apply.

`apply` can be run again at any time and changes only what differs. Every step is a
`helm upgrade --install` or a `kubectl apply`. A scale set the setup no longer names is uninstalled.
On its first run, `apply` stops after BuildKit because the secret is missing, and prints what to
create. Starting Colima makes its VM the current kubectl and docker context, so `apply` switches both
back afterwards. Every kubectl and helm call names the plan's context and never uses the current one.

For a host setup, `apply` downloads the runner (checked against its sha256) into its folder,
registers it, and writes and loads its launchd agent (`~/Library/LaunchAgents/actions.runner.<owner>-<repo>.<name>.plist`,
logs in `~/Library/Logs/` under the same name), each only when missing or changed. On Linux every
runner is an account's, with a systemd unit of its own ("On Linux" below). Registering
takes a short-lived token that `apply` fetches with `gh api` (admin on the repository) and hands to
`config.sh`, never to a file or the screen. When gh can't fetch it, `apply` prints the command for
someone who can. `status` shows the agent's state and GitHub's view of the runner (online, busy);
`remove` unloads the agent and unregisters the runner, keeping its folder.

## In a workflow

```yaml
jobs:
  image:
    runs-on: pronto-arc
    steps:
      - uses: actions/checkout@v4
      - run: docker buildx create --name shared --driver remote "$BUILDKIT_HOST" --use
      - run: docker buildx build --platform linux/arm64 -t app:ci .
```

Each runner pod has `$BUILDKIT_HOST`, the address of the shared BuildKit
(`tcp://buildkitd.buildkit.svc.cluster.local:1234`). `docker/setup-buildx-action` works too, with
`driver: remote` and `endpoint` set to that address. To get the image out of BuildKit, push it
(`--push`) or export it (`--output`). No local daemon holds it.

A host runner's job runs on the Mac:

```yaml
jobs:
  check:
    runs-on: [self-hosted, macOS, pronto-mac]
    steps:
      - uses: actions/checkout@v4
      - run: ./saytw test
```

## On a Mac (caveats)

- **A host runner is the person's own account, unless it has one of its own.** A runner with no
  `user` is a LaunchAgent in the applier's session: its jobs read their home (gh's login, gcloud's,
  the keychain's), so it serves private repositories whose writers they trust, never a public one,
  where a fork's pull request would run on the Mac. A step that changes global state (`git config
  --global`, an install) changes theirs: a job keeps it in `$RUNNER_TEMP` (`GIT_CONFIG_GLOBAL`).
  A runner with a `user` is a LaunchDaemon (`/Library/LaunchDaemons/<label>.plist`, root's) run as
  one of the setup's `accounts`: a hidden account with no password, a group of its own and a home of
  mode 700, in no group of the applier's (never `admin`), so it reads nothing of the applier's. Its
  runner folder is `/Library/pronto-runners/<name>/runner`, outside its home: root's
  parent, so it can neither rename nor replace it. The folder is `root:<group>` mode 750, readable by the
  account's own group alone (`.credentials*` included), and root's but `_work` and `_diag`, which are the
  account's, mode 700. The runner is registered with `--disableupdate`, as the account while the folder is
  its own (`install-as`, `register-as`), then `lock`ed. Before the lock or the unlock changes who owns the
  folder, the account is quiesced, so nothing it left behind (a setsid, a double fork, a crontab, an at job, a
  user-domain launchd job) races the chowns: the daemon, the user and gui
  domains are booted out and proven empty, and its processes killed (as the account, three tries). An unlock checks the same (no mount, hard link or odd name), strips ACLs and flags, then chowns
  the subtree and then the folder. Two runners never share an account, and a work folder is a plain name. install-as quiesces first, and register-as and unregister-as check the account quiet again. A lock makes the folder `root:wheel` 700 first and grants the group nothing until
  the tree has passed: no mount point (the folder itself included), hard link (a FIFO or socket too), tab or newline in a name, or link into `_work` or `_diag`; the
  ACLs and flags stripped (and none left); the tree made root's and closed; then the folder held to the tarball's `tree.mtree` (beside the folder, recorded by
  root at install from the checked tarball: type, sha256 and link of each entry), with `_work`, `_diag` and the
  state config.sh writes (`.runner*`, `.credentials*`, `.env`, `.path`, `.service`, each a plain file) outside it,
  so a changed, extra or missing file refuses the lock. Root then writes `.path` itself and checks it and `.env` (a
  `LANG` at most), the group may read the tree, root makes `_work` and `_diag` (a plain `mkdir -m 700`, then chown
  to the account) and the folder goes to `root:<group>` last (chowns never follow a symlink and never enter `_work`
  or `_diag`). config.sh runs as the account with the system's PATH, never the runner's own. The runner's tarball is copied to a root-only file, checked
  there against the pinned sha256 and only then extracted as the account. Logs are under
  `/Library/Logs/pronto-runners/<label>/` (root's; launchd makes the files), and a
  root-owned `job-started.sh` in `/Library/pronto-runners/<name>/` runs before every
  job (the plist's `ACTIONS_RUNNER_HOOK_JOB_STARTED`, which the account cannot edit), generated from the setup:
  - a `role: "pr"` account runs pull requests' code. Its hook probes the account on every job and
    fails the job unless it is that account, in none of `forbiddenGroups`, cannot list any other
    account's home, finds no gh, gcloud, git or ssh credentials and no keychain item for github.com,
    cannot write `protectedPaths` (what other accounts execute) and has no token-like variable in
    its environment, and unless a connection to each of the setup's `probePorts` on 127.0.0.1 (the
    services the applier listens on: Ollama, adb, the IAP tunnel) is refused (`loopback reachable
    (PRONTO-1093)`). Its `env` defaults to its own slot pool (`STACK_POOL=/tmp/pronto-stacks-<user>`,
    reading holds through `STACK_HOLD_POOLS`, a `path:uid` list) and to its own loopback ports, next.
  - **a `pr` account's loopback is its own ports.** Another account's processes share the machine's
    loopback, so the applier's services (and local stacks, flagd, tunnels) would answer a pull
    request's code. Each `pr` account has `portSlots` (10) slots of 100 ports from `portBase` (41000 to 48000, a
    multiple of 1000, always written, never defaulted: a default by its place in the list would move the ports of the
    accounts after one that leaves, under a running job; the bases never repeat): its daemon gets them as `STACK_PORT_BASE` and `STACK_SLOTS` (pronto's
    `tests/slot.ts`), so its stacks listen there. The plan's `pf` is a root-owned anchor file (`pf.file`,
    `/etc/pf.anchors/com.bsoneca.pronto-runners`) with, for each such account, three rules on `lo0`, matched by
    the connecting socket's `user`: a `pass out quick on lo0 proto { tcp udp } ... port <range>`, a
    `block return out quick on lo0 proto tcp ... flags S/SA` (new connections only: a stack's own reply, its SYN-ACK from
    a port of its range to the client's ephemeral port, also leaves lo0 and must pass) and a
    `block return out quick on lo0 proto udp`. The first three match the interface, not addresses: traffic to this machine's own
    addresses (its LAN address, its global IPv6 address, fe80::1%lo0) is delivered on lo0, and a `(self)` address list
    matches nothing on macOS (xnu's pf maps `self` to the pseudo-interface `ALL`, which has no addresses) and is expanded
    once, at load, anyway. But a socket can be bound to another interface (`nc -b en1 <the en0 address> <port>`, no privilege),
    and then the connection leaves on en1 and comes back through the LAN, past those rules: so two rules follow, a
    `block return out quick on ! lo0 proto { tcp udp }` to 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 100.64.0.0/10 (VPNs, a VM),
    169.254.0.0/16, 224.0.0.0/4 and 255.255.255.255, and a `block return out quick on ! lo0 inet6 proto { tcp udp } from any to any`
    (this Mac's global IPv6 address is in no private range, so a list of ranges would miss it; a pr job keeps IPv6 only on lo0,
    in its own ports, which the first rule passes). These two apply on every interface but lo0: on lo0 the first three rules decide everything, and a stack's own reply (its SYN-ACK to an ephemeral port, from a port of its range) leaves lo0 too, which a block without `flags S/SA` there would refuse, over ::1 or through the Mac's LAN address. By reading, nothing a pr job needs is IPv6 only or on the LAN:
    the hosts its jobs reach (GitHub, the registries and package CDNs) answer over IPv4 and the refused IPv6 connection fails at
    once so the client falls back; DNS goes through root's resolver socket, which no rule matches; a job that reaches a Colima VM
    or a LAN host (its address is in a private range) fails by design, as one that uses the applier's loopback ports does. Unproven here.
    Passing traffic by source port would let a job pick its source port and reach Ollama, so UDP replies
    on loopback outside the range stay blocked: no pr stack may need them. Nothing in this repository opens a UDP
    socket. In the seven apps the one UDP on loopback is Caddy's HTTP/3 on a stack's door (its `Alt-Svc: h3` header): a client's
    datagram to the door passes, the door's reply is blocked, and a browser should fall back to TCP as it does for any broken
    QUIC (unproven here); nothing else listens on or sends UDP there, and DNS and mDNS go through root's socket.
    No rule names another account, so the applier's traffic matches nothing, **but rules in the anchor have two effects on
    the whole Mac that nobody has measured here**: per xnu's pf they turn off macOS's user-space network path (skywalk flow
    switching), and set a flag tied to private proxying, which may turn off iCloud Private Relay. A LaunchDaemon (`pf.label`)
    loads the file at boot with `pfctl -E -a <anchor> -f <file>`. The anchor is `com.apple/250.pronto-runners`
    (`pf.anchor`) because /etc/pf.conf, which macOS rewrites and `apply` never edits, evaluates only `anchor "com.apple/*"`;
    an anchor of another name loads and matches nothing. `apply` installs the rules beside their file and parses them there
    (`pfctl -n`) before they replace the good one, writes the daemon's plist, loads the rules with a command whose result it
    checks, looks for each account's uid in the loaded rules (launchctl does not report pfctl's result), then loads the
    daemon; after every `pr` account exists and before any daemon of one starts. It reads the loaded rules too, so a flush
    or a failed load is written again rather than judged current by its files. A job that needs a listener of the applier's
    on loopback now fails; the probe makes it loud.
  - **the rules name accounts by login**, and an unknown login fails the whole anchor, so they are written again
    whenever the setup's `pr` accounts change. An account the installed rules name that the plan no longer does is leaving:
    a runner whose daemon still runs as it (a runner moved to another account, or its account taken out of the setup) is stopped first, as that account, by
    a `remove-daemon` before the rules are written, and left as it is, with the old rules in place, while it runs a job; any
    other process of it refuses the apply before it changes anything, saying how to stop it (remove the daemon's plist too, or it comes back at boot). When the
    last `pr` account leaves the setup the filter is taken off, once none of its accounts has a process. If the pf step is skipped (a runner of a leaving account is
    busy), no `pr` runner's daemon starts. `remove` refuses in the same way while a leaving account runs. `remove` takes the filter off
    last, once every `pr` runner's daemon and processes are checked gone (anchor flushed, daemon unloaded, files removed; pf
    stays enabled), and leaves it on if one cannot be stopped. If a runner's daemon starts at boot before the filter is
    loaded, its hook refuses the job.
  - **known limits of the filter** (to accept before the first `pr` account): a job that listens on a random loopback port (port 0) is refused, since only the account's range passes, so a `pr` account can run only what takes its port from `STACK_PORT_BASE`. Several unit suites in bsoneca/pronto and in this repository listen on a random port (aprende `probes.js`, Studio `flags.js`, `play.js`, `repos.js` and `sandbox.js`, coach `garmin.js`, `tools/flags` `launcher.js`, and this repository's `harness.js`, `github.js` and `identity.js`), so no `pr` account takes the `pronto-gate` label until they do (its own issue). UDP from a `pr` account by a shared `*:5353` socket may reach an owner listener one way (root check 22), and UDP replies on loopback outside the range stay blocked.
  - **the hook proves the filter on every job**, whoever is listening, on each address lo0 delivers: for 127.0.0.1, ::1
    and fe80::1%lo0 it opens a listener of its own on a port outside the account's range (its `outsidePort`, 49000 and up
    by four per base, trying four in turn), confirms with `lsof` that it is listening (else it refuses the job), and requires
    its own connection to it to be refused (`loopback filter not loaded`); it opens one at the end of the range (the last
    port of the last slot, trying the last four: pronto's `tests/slot.ts` gives a stack ports from its slot's first, the door,
    up, one each for its `_PORT` variables and literals, and refuses an app of more than 100; the largest of the seven names 30
    `_PORT` variables, plus its literals) and requires its connection to succeed (`own range blocked`: the filter must not break
    the account's stacks). It stops only the pids it started, on exit. `probePorts` are checked as well. Two runners on one
    `pr` account run their hooks at once: in the one test that was made (two `nc` listeners of one user on one port) both
    bound it, and none was made with two users; each hook's check uses a listener it confirmed itself, tries another port when its own does not
    open, listens with `nc -k -l` so a connection of another hook does not use the listener up, and kills only its own pids, so one hook's cleanup cannot end the other's check. Not proven on a live pf.
  - a `role: "trusted"` account runs what the runner `admits`: workflow files (at a ref, on
    events). Its hook refuses a `pull_request*` event, anything but a listed (workflow at its ref,
    event) pair of the runner's repository, and a home that is not mode 700. A trusted runner with
    no `admits` does not vet: no runner of an account that is not a `pr` one runs without a policy.
  - a trusted account's PATH is `/usr/local/<account>/bin:/usr/bin:/bin`: that folder is root's, and the
    hook refuses unless each of `trustedTools` (gh, git, jq) resolves to a file root owns. The one tool put
    there is gh, pinned like the runner (`versions.gh`: the release asset's sha256, the binary's path in it
    and the binary's own sha256, per platform): installed beside its place, checked, refused if it links
    anything outside /usr/lib and /System (`otool -L`), then renamed onto its place; the state check compares
    the installed file to the pin. git and jq are the system's (/usr/bin), never Homebrew's, whose libraries
    the applier can write. Which tools are trusted is data in the setup.
  - another runner of one account is a `sharesAccount: true` runner with the same `user` and a name of its own (a folder, daemon and registration of its own; it needs another runner of that account that is
    not a sharer): jobs of one account at once, as the label of the runners names, such as pronto-release-2 and pronto-release-2b; an account may have any number. Applying any of them stops the account's processes: a step that does is held while any runner of that account is busy, and the other instances' daemons are started again afterwards (runners.ts).
  - an account's `uid` can be pinned (`accounts.<login>.uid`, 510 to 999) when something must name it before it exists, such as
    another account's pool uid in `STACK_HOLD_POOLS`; `apply` keeps it, or refuses when the machine already has that uid or gid.
  - every file root installs (hook, plist, gh) is checked against the sha256 the plan renders before it is
    installed, installed beside its place, checked there and renamed onto it; a registration or removal
    token goes in on stdin, never in an argument: not an account's, nor the applier's own runners'.
  - an applier's own runner (no `user`) may `admit` workflows: it stays a LaunchAgent, behind the same hook.
  - `role: "owner"` (with `existing: true`) names an account already on the machine, the applier's: it
    is not created, and no runner runs as it. It can write its own home and its LaunchAgents, so it is
    trusted with nothing; a `pr` account's probe keeps its home out of reach. **A workflow that holds
    `OWNER_MERGE_TOKEN` or any other environment secret must never be routed to a runner with no `user`,
    nor to one of an owner account**: such a runner is only as safe as the applier's own account.

  Moving a runner to an account is setting its `user`: `apply` creates the account (`sudo -n`),
  waits until GitHub says the runner is idle, unregisters it from the old folder (kept) and its agent,
  registers it again from the account's, under the same name and labels, and writes its hook, then its
  daemon. Where sudo asks for a password, `apply` prints the exact commands, in order, and stops;
  it never prompts. Setting `user` back to empty and applying moves it back (the old folder is
  still there). A setup with no `user` renders exactly what it did before.
- **A host runner's heavy jobs claim the machine.** A stack, `integrate@local` or a rehearsal on
  a host runner runs through the repository's `tests/slot.ts` (`--weight <n> -- <command>`), so CI
  shares the stack budget with the person's own stacks and waits for a release.
- **Its agent starts at login.** A LaunchAgent runs in the person's session: after a reboot, the
  runner is back once they log in (automatic login keeps it unattended).

- **Runners are linux/arm64.** They run Linux jobs in the VM, not macOS ones. A gate that runs host
  processes on macOS (`./saytw integrate@local`) is not theirs to run. An amd64 image (Cloud Run's)
  builds in Cloud Build (`gcloud builds submit --tag`, as `billing/release.nu` does), never under
  QEMU here: a Colima setup can't `emulate`, since amd64 steps under QEMU took about 2 cores and
  10 GB on the Mac Studio and starved its release rehearsals.
- **The VM shares the Mac's cores.** Colima doesn't reserve its CPUs, but jobs use them while they
  run. bsoneca/pronto's `tests/slot.ts` budgets every core (`STACK_BUDGET`, 18 on the Mac Studio) for
  local stacks, so lower it by the VM's `cpus` (6) when runners and rehearsals run at once.
- **Runners work only while the Mac is awake and online.** Queued jobs wait until then. GitHub cancels
  a job left waiting for 24 hours.
- **Its own profile.** A Colima setup gets a profile of its own (`arc`), so the `default` VM someone
  uses for Docker is left alone. `colima delete -p arc` removes everything `apply` made.

### Proving the packet filter (not proven here: the owner decides)

Nothing above was loaded on a machine. `tests/unit/probes.js`'s `pfVerdict` is a MODEL of pf, not pf: it reads the plan's rules in order, takes the first `quick` rule that matches a packet, and the cases in `tests/unit/runners.cue` pass a pr job's own-stack traffic (the SYN, and the SYN-ACK and data back, over 127.0.0.1, ::1 and the LAN address, and a public host on en0) and refuse the rest; the live version is the list below. After the first `pr` account is applied (`<pr>` its login, `<uid>` its uid, `<base>` its `portBase`, `<end>` the last port of its range), as an administrator, each with its expected result:

1. pf is enabled: `sudo pfctl -s info | head -1` says `Status: Enabled`.
2. The main ruleset evaluates the anchor and nothing earlier passes lo0 first: `sudo pfctl -sr` lists `anchor "com.apple/*" all`, and no `pass quick` on lo0 (or on all interfaces) before it.
3. The loaded rules show each account's uid: `sudo pfctl -a com.apple/250.pronto-runners -sr` has, for each `pr` account, a pass rule `on lo0 ... port <base>:<end> user = <uid>` and the two blocks (`flags S/SA`, then udp) with the same uid, and no rule with the applier's uid.
4. Owner listeners on 0.0.0.0 and on :: answer the owner on every own address, and refuse the pr account on every one. As the applier start `python3 -m http.server 40990 --bind 0.0.0.0` and `python3 -m http.server 40991 --bind ::` (note the pids); `nc -z -G 1 <address> 40990` and `40991` return 0 for 127.0.0.1, `$(ipconfig getifaddr en0)`, ::1, fe80::1%lo0 and the global IPv6 address; the same with `sudo -u <pr>` return 1 at once for every one (also Ollama: `sudo -u <pr> nc -z -G 1 127.0.0.1 11434`, 5037 and 2222).
5. A source port inside the range is refused: `sudo -u <pr> nc -z -G 1 -p <base+5> 127.0.0.1 40990` returns 1.
6. The pr account's own listener answers the pr account and the owner: `sudo -u <pr> python3 -m http.server <base> --bind 127.0.0.1` (note the pid); `sudo -u <pr> nc -z -G 1 127.0.0.1 <base>` and, as the applier, `nc -z -G 1 127.0.0.1 <base>` both return 0.
7. UDP to an owner listener does not arrive: the applier runs `nc -u -l 127.0.0.1 40992`; `echo x | sudo -u <pr> nc -u -w 1 127.0.0.1 40992` shows nothing on the listener.
8. An address added later to lo0 is covered: `sudo ifconfig lo0 alias 127.0.0.2 up`, repeat 4 for 127.0.0.2 and `sudo ifconfig lo0 -alias 127.0.0.2`.
9. A background URLSession started as the pr account does not reach an owner listener (a small signed app or `sudo -u <pr> swift` script using `URLSessionConfiguration.background` to `http://127.0.0.1:40990/`): the listener sees no request. If it does, no pr account may be used until that is closed.
10. A flush refuses the next job and a reload admits it: `sudo pfctl -a com.apple/250.pronto-runners -F rules`, a pr job's hook says `loopback filter not loaded`; `sudo launchctl kickstart -k system/com.bsoneca.pronto-runners.pf` (or apply again), and the next job passes its hook.
11. A broken file leaves the old rules loaded: apply with an edited rules file in the stage (the `pfctl -n` of the `.new` file fails and the step stops before the `mv`): rules and `/etc/pf.anchors/com.bsoneca.pronto-runners` are as they were.
12. All of it still holds after a reboot: `sudo launchctl print system/com.bsoneca.pronto-runners.pf | grep -E 'state|last exit'` says last exit code 0, and 1 to 11 repeat (a runner's daemon that starts before the filter has its jobs refused by the hook).
13. AirDrop, a VPN, a Colima port forward, a local stack and iCloud Private Relay work as before (and Private Relay, Settings, iCloud, shows on).
14. Bypasses by interface (the two last rules). Each command first as the applier, which must return 0 (the listener answers; else the check proves nothing), then as the pr account (`sudo -u <pr>`), which must return 1: `nc -z -G 1 -b en0 <the en1 address> 40990` and `nc -z -G 1 -b en1 <the en0 address> 40990` (on macOS `nc -b` binds to an interface; each against the other's address), over IPv4 and IPv6, and `-s <the other address>`, all against the owner's listeners on 0.0.0.0 and ::.
15. A UDP broadcast to the LAN, with a script that sets `SO_BROADCAST` (`nc -b` binds an interface and sends nothing): `python3 -c 'import socket;s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM);s.setsockopt(socket.SOL_SOCKET,socket.SO_BROADCAST,1);s.sendto(b"x",("255.255.255.255",9))'`. As the applier first, with `sudo tcpdump -ni en0 udp port 9` running: the packet shows. Then as `sudo -u <pr>`: no packet shows.
16. The Mac's own VPN address and a VM's address (Colima's, 192.168.5.x) are refused for the pr account, over a listener of the applier's on each.
17. A leftover process of an old account, through apply and through the printed commands: with a pr account taken out of the setup and a process still running as it, `apply` refuses and changes nothing (the loaded rules are as before); with sudo needing a password, the printed commands stop the account that leaves, wait for its runner to be idle, and the rules are not written before.
18. `remove` while a leaving account runs refuses and changes nothing.
19. Two hooks of one account at once, 20 times (two runners of the account started together): both pass, every time.
20. Before the first apply, by hand: with the rules written to a file by hand and loaded once with `pfctl -a <anchor> -f`, `pfctl -a <anchor> -sr` prints `user = <uid>` and `port <base>:<end>` exactly as apply looks for them (`plan.js`'s `loadedRulesOk` and the step's own check depend on both strings). The seven address ranges of the interface rule may print as a table (`<__automatic_N>`, its members from `pfctl -a <anchor> -sT`) instead of an inline list: both are fine.
21. A pr account's own listener in its range answers the pr account on 127.0.0.1, on ::1 and on the Mac's LAN address (`$(ipconfig getifaddr en0)`), with the rules loaded: `sudo -u <pr> python3 -m http.server <base> --bind ::` (dual-stack) and `nc -z -G 1` to each address returns 0.
22. One-way UDP from a pr account by a shared port, a known limit to accept or not before the first pr account: as the pr account, send UDP from a `*:5353` socket with `SO_REUSEPORT` (`python3 -c 'import socket;s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM);s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEPORT,1);s.bind(("",5353));s.sendto(b"x",("127.0.0.1",40992))'`) to the owner's `nc -u -l 127.0.0.1 40992`. By pf's source the datagram may arrive, because the owner of the older socket on that port is the one the rule matches: the limit is one-way UDP, and no reply comes back to the pr account.

Stop the listeners by the pids noted. To take the filter off: `runners.ts <setup> remove`, or by hand `sudo pfctl -a com.apple/250.pronto-runners -F rules`, `sudo launchctl bootout system/com.bsoneca.pronto-runners.pf`, and remove `/Library/LaunchDaemons/com.bsoneca.pronto-runners.pf.plist` and `/etc/pf.anchors/com.bsoneca.pronto-runners` (pf stays enabled: `sudo pfctl -d` turns it off, which also stops macOS's own anchors).

## On Linux: a trusted runner

For a machine (Ubuntu 24.04) that holds production credentials, so it fails closed. The setup
`bsoneca-lenovo` runs only bsoneca/pronto's `cd.yml` `release-plan` and `release` jobs from main, as
the account `pronto-cd` (no sudo of its own), on `pronto-cd-linux-plan` and a pool of release runners,
`pronto-cd-linux-release` and `-2` to `-5`, one for each app the release job may carry (`_releaseApps` in
`setups.cue`: cd.yml releases one app per runner at a time, so the pool needs a runner for every app or
the apps queue behind one another). The release runners share one label, `pronto-cd-linux-release`, and
are instances of one account's runner (`sharesAccount`); each is persistent and registered with
`--disableupdate`.

```sh
deno run -A runners/runners.ts bsoneca-lenovo apply   # on the machine, as an account with sudo; gh with admin on the repo
```

- **The schema** refuses a `pr` or `owner` account, a runner without a `user` or `admits`, and an admit
  that is not at `refs/heads/main`, has no `jobs`, or names an event other than `workflow_run`,
  `schedule` or `workflow_dispatch`. An `env` name must be a plain one, never `ACTIONS_*`, `RUNNER_*`,
  `HOME`, `PATH`, `BASH_ENV` or `ENV`; a value has no space, newline or quote.
- **The job-started hook** (`/opt/pronto-runners/<name>/job-started.sh`, `root:root` 755) refuses the job
  unless all hold: the account; `GITHUB_REPOSITORY`; `GITHUB_REF` `refs/heads/main`; a listed
  `GITHUB_WORKFLOW_REF`, `GITHUB_EVENT_NAME` and `GITHUB_JOB` together; a `$HOME` of mode 700; `gh`,
  `git` and `jq` resolving to files root owns. An unset variable refuses.
- **No re-runs**: `GITHUB_RUN_ATTEMPT` must be 1. To run a failed release again, start a new run.
- **A `workflow_run` job** also needs its event file (`jq` on `$GITHUB_EVENT_PATH`) to say the earlier
  run was a `push` whose head repository is this one.
- **The unit** (`root:root` 644) runs as the account with the hook in its environment (its last line),
  `NoNewPrivileges=yes`, and the runner's folder read-only but `_work` and `_diag`. A runner's `bindReadOnly`
  (`source:target`, each an absolute path) adds `BindReadOnlyPaths=` lines: the way the account's own deno and mise
  appear on the root-owned PATH (`/usr/bin:/bin`), their targets files root made, empty. What the unit holds is
  the whole of it: a drop-in under `<unit>.service.d/` would override the declared unit, so the apply is not
  the machine's setup while one exists. An account that says `linger: true` has `loginctl enable-linger` run
  again with its daemons: every step that stops the account turns lingering off (it ends the user manager),
  and what runs in it, rootless podman's socket, would be gone. Its crontab is removed the same way and is not
  restored by the apply: save it before and put it back after.
- **The folder** is `root:<group>`, folders 750 and files 640 or 750, but `_work` and `_diag` (the
  account's, 700). The lock refuses a mount point, a hard link, a link into `_work` or `_diag`, and any
  difference from the list of the checked tarball (`tree.list`, root's). It removes `svc.sh`.
- **Shared state**: the release runners are one account's, so they share its home and what cd keeps there. Each
  piece is keyed by app, by holder or by lock, never by runner, and cd.yml runs one release per app at a time, so
  two apps never touch one key: release-cron's folder, run lock, pause and checkout per app
  (`~/.cache/pronto/release-cron/<app>`, `~/pronto-release-cron/<app>`), its run records per app, the pause latch
  per app (`/etc/pronto-cd/pause/<app>`), `~/.cache/pronto/release-active` (one file for the machine, kept by the
  first live run and removed only by its own pid), the slot pool (a folder and a pid for each holder, the budget
  counted over all of them, `STACK_POOL` one for every runner), the account's one rootless podman and its
  `pronto-node-build` builder (made when missing, shared on purpose), mise's installs (a lock for each tool
  version) and deno's cache, and the age key (read, never written). What a runner keeps of its own is its `_work`
  (the job's checkout, `RUNNER_TEMP` and the gcloud config in it), its `_diag` and its hook. A release-cron
  checkout (and the bisect's) has a bare repository of its own beside it, `~/pronto-release-cron/<app>/repo.git`,
  fetched from origin's address, never one registered in a runner's clone: that clone's config holds the job's
  token while its checkout runs, and a runner's folder can go.
- **Order**: lock, hook, unit, and every daemon of an account after all the account's other steps: a step that stops the account kills the processes of every runner of it, a job one took included, so no daemon starts before the last of them. A changed hook restarts only its own unit. The runners share an account,
  so a step that stops its processes waits until every runner of the account is idle, and starts the others again after.
- **Before the first apply**, install the system's `gh`, `git`, `jq` and `curl` (nothing is pinned or
  copied on Linux: the trusted PATH is `/usr/bin:/bin`). `apply` creates the account (home 700, no
  password, no extra groups). One you made yourself must be in no `sudo` or `docker` group and have a
  home of mode 700 (Ubuntu's default is 750, which the hook refuses).
- There is no `--committed` apply on Linux; `runners/rendered/bsoneca-lenovo.json` (applier `bruno`,
  home `/home/bruno`) is there to review, and ci keeps it current.

## Tests

[`tests.cue`](tests.cue) renders a user's setup on a Mac, an organization's setup on a cluster it
reaches and a host setup, and checks the plans with `cue vet`. The apply rules' cases are suite `runners`.

```sh
./saytw --script tools.nu cue vet -c ./runners
./saytw --script tools.nu cue vet -c -t setup=bsoneca-mac ./runners/export
deno test --no-config --allow-read --allow-write --allow-env --allow-run --allow-net tests/unit.ts -- runners
```
