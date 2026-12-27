# pronto-infra

An operator's Google Cloud state, kept in CUE and applied by OpenTofu with the operator's own
`gcloud` login. The state says what a project holds (its services, IAM, service accounts,
Artifact Registry repositories, buckets, secrets, Cloud Run jobs and services, databases, API
keys, Identity Platform, budgets, Firebase Hosting sites, and Cloud Monitoring's notification
channels and alerting policies);
`cue export` turns it into OpenTofu JSON; two verbs plan and apply it. Nothing about any one
account is in this plugin: projects, billing and members are all the operator's own state.

```text
infra/
  schema.cue    #State, #Project, #Backend: what the state may say, and what it refuses
  tofu.cue      #Plan: the state and a backend in, OpenTofu JSON (plan.tofu) out
  host.cue      the files written into the operator's folder (#Host)
  say.cue.txt   the verbs written there: setup, generate, lint, verify@infra, release@infra
  plugin.nu     a folder's copy of it fetches this plugin at its plugin.pin (below)
  plugin_test.nu  its cases, and the verbs' snippets run in folders of their own
  export/       the host's files by tag, for bin/pronto-infra
  tests.cue     the schema's constraints and the export's output, checked by cue vet
  test.nu       every plan of tests.cue and the example, exported whole and run through tofu validate
```

## Set up a folder

In a repository of your own (a pronto app's, or one for infra alone):

```sh
<this repo>/bin/pronto-infra infra example.com/infra@v0 my-org-infra-tfstate my-admin-project
cd infra
cue mod get github.com/bsoneca/pronto-plugins@v0     # the schema and the export, imported
./saytw --script tools.nu mise trust .mise.toml
./saytw --script tools.nu mise install
gcloud auth login                                     # in a terminal of your own
./saytw setup                                         # the state bucket, then tofu init
```

The arguments are the folder, its CUE module path, the bucket OpenTofu keeps its own state in
and the project that holds the bucket. `setup` makes the bucket (versioned, uniform access,
public access prevented) when it is not there. A backend another stack made (`existing: true` in the backend) is only read: `setup` fails when the bucket cannot be read, and never creates or changes it. `bin/pronto-infra` writes `state.cue`, `cue.mod/module.cue` and
the `saytw` launcher once and leaves them yours; it rewrites `.say.cue`, `.mise.toml` and
`.gitignore` each run.

## A folder that pins the plugin

A folder that cannot use a CUE registry keeps `plugin.pin` (a full commit id of this repository), `plugin.nu` (a copy of [`plugin.nu`](plugin.nu)) and
a git-ignored `cue.mod/pkg/`. After a checkout, and after a change of the pin, run `./saytw --script tools.nu nu plugin.nu` in the folder: it fetches
the pinned commit (and nothing else), checks it got that commit, and writes the copy and `.say.cue`. `setup`, `generate` and `lint` fetch nothing: they
stop with that command when the copy is missing. `verify@infra` and `release@infra` run `plugin.nu check` first, which fetches the commit again and
refuses on any difference in `.say.cue`, `plugin.nu` or the copy, on an unreachable network, and on a `plugin.nu` beside no `plugin.pin` or older than this one
(copy this file over it). A folder with neither file is as it was. The check protects the git-ignored copy (and refuses a copy under `cue.mod/gen` or `cue.mod/usr`, which CUE merges into it); the committed files (`.say.cue`, `plugin.nu`, `plugin.pin`) are protected by review. The export of the plan is written to `tofu/main.tf.json` whole or not at all; a folder's own
committed generated files should be written the same way (the snippet `_export` in `say.cue.txt`).

## The state

`state.cue` is `plan: infra.#Plan & {backend: {...}, state: projects: {...}}`;
[`examples/infra/state.cue`](../examples/infra/state.cue) is a whole one, with invented
projects. A project says its `id`, its `billing` account and the rest of what it holds.

| Field | |
| --- | --- |
| `adoptAll` | OpenTofu applies everything the project says. Default `false` |
| `adopt` | while the rest is a draft: only these, by kind and name (`adopt: iam: ["roles/viewer"]`) |
| `create` | OpenTofu makes the project too, and everything in it new, with nothing to import |
| `iam` | authoritative for each role named: its members are exactly these; roles not named are left as they are |
| `members` | single grants of a role whose other members someone else keeps |
| `secrets` | the secret and who may read or add versions; a value is never written, `source` says who puts it. `file` adds a file of your repository, beside the state folder, as a new version whenever it changes; `text` does the same for text the state builds from its own facts; `random` has OpenTofu make the value once (a key nobody needs to know) |
| `fresh` | of what is adopted, what does not exist yet, by kind and name: made, never imported (one that is not there cannot be imported). A binding has its own entry, so an existing parent can get a new one: `serviceAccountIam: ["account/role"]`, `repositoryIam: ["repository/role"]`, `bucketIam: ["bucket/role"]`, `runServiceIam: ["service"]`. Buckets and secrets say so with `made`, and a secret's grants with `newGrants` |
| `runJobs` | the image is the one it is made with; OpenTofu leaves a later image as it finds it |
| `runServices` | the image is chosen here, so applying is releasing it. `sidecars` adds named containers beside the one serving the port (a proxy it reaches on localhost, a Managed Prometheus collector reading a `secretFiles` scrape configuration). `minInstances` keeps instances running, `concurrency` caps the requests each serves; `cpuIdle: false` keeps the CPU between requests (billed by the instance); `domain` maps a custom domain (its DNS record is the registrar's) |
| `sqlUsers` | users of a Cloud SQL instance, by instance and name: OpenTofu makes a password (alphanumeric, random) and writes it as a version of the secret named, and, for `url`, as a postgres URL over the instance's socket. Cloud SQL puts such a user in `cloudsqlsuperuser`; narrowing it is the database's |
| `sqlBackups` | the automated backups of a Cloud SQL instance someone else makes (a release engine), by instance: a daily backup starting at `startTime` (UTC), `retainedBackups` kept (7), and point-in-time recovery with `transactionLogDays` of logs (3). The instance is imported and never destroyed; every other setting is its owner's and ignored. Turning point-in-time recovery on or off restarts the instance, so apply that at a quiet hour |
| `notificationChannels` | Cloud Monitoring's email (`email`) or Pub/Sub (`pubsub: topic`, an `alertSubscribers` name) channels, by a name of your own; made, never imported |
| `alertPolicies` | PromQL alerting policies, one per entry of a JSON file beside the state folder (pronto-journeys' `observability/journeys.alerts.json`), sent to the channels named; OpenTofu reads the file at plan time, so the policies follow it. `policies` holds the same entries inline, by name, in the state (a `file`, `policies`, or both) |
| `alertSubscribers` | a subscriber to the project's alerts, by the name of its channel: `file` (a JSON file beside the state folder, pronto-alerts' `observability/alerts.subscriber.json`, naming `topic`, `subscription`, `ackDeadlineSeconds` and `messageRetentionDuration`) and `subscribers` (members that may pull). Made here, never imported (adopted by `topics`, its channel by `notificationChannels`): the Pub/Sub topic, a pull subscription that never expires, `roles/pubsub.publisher` on the topic for Monitoring's notification account, `roles/pubsub.subscriber` for the subscribers, and a `pubsub` notification channel named as the entry (`notificationChannels: x: pubsub: topic: "x"` is made for you). The channel is sent every alert policy and uptime check of the project, but those that set `toSubscribers` to `false` (none) or to a list of topics to skip; one that opts out of a subscriber never names its channel, `subscribers` is never `allUsers`, a topic has one channel, and the topic and subscription are kept (`prevent_destroy`). Monitoring's notification service agent is made first (`google_project_service_identity`, google-beta) |
| `metricDescriptors` | custom metrics by type (`custom.googleapis.com/...`): `displayName`, `description`, `kind` (GAUGE), `valueType` (INT64), `unit` (1) and `labels` by key (STRING unless `valueType` says otherwise). Made here, never imported, so a PromQL alert policy that reads the series is valid before its first point (Cloud Monitoring refuses one on a metric it does not know); every alert policy of the project waits for them |
| `uptimeChecks` | outside HTTPS checks, by a name of your own: `host`, `path` (`/`), each of `regions` (USA, EUROPE, SOUTH_AMERICA, ASIA_PACIFIC; at least three) every `period` (60s), and an alert policy on each that mails its `channels` when `failingLocations` (2) or more checker locations fail (each region group runs from several) for `window` (300s). Made, never imported |
| `found` | of a project this state makes (`create`), what someone else made in it first: `serviceAccounts` by name, `members` by role. Imported, not made |
| `apiKeys` | a key by its id: its display name, the services it may call and a browser key's referrers. The key string is never in the state |
| `identityPlatform` | the project's config (adopt it as `identityPlatform: ["config"]`): phone sign-in, the SMS regions allowed, authorised domains and blocking functions. What it does not name, such as reCAPTCHA's SMS defence, is left as it is |
| `budgets` | a budget on the project's billing account, by a name of your own, imported by its `id`: amount, period, the projects and services it watches, and its alert thresholds of current and forecast spend |
| `workloadIdentityPools` | workload identity pools by id, each with `providers` (OIDC: `issuer`, `jwks` as JSON text uploaded as jwks_json, `allowedAudiences`, `mapping`, `condition`); made, never imported. A pool not declared (GitHub's) is never touched; grant on it through the iam kinds with a `principal:` member |
| `hostingSites` | a Firebase Hosting site by its id; what it serves is deployed elsewhere. It brings in the `google-beta` provider |

Identity Platform, Billing Budgets and Firebase refuse a user's login without a quota project, so
their resources use a provider alias per project (`google.<project>`, `google-beta.<project>`)
that bills that project (`user_project_override`).

What the project already has is imported, never made again, so a first plan of a live project
shows only the difference between it and the state. `cue vet` refuses a project id, a billing
account, a member, a bucket name or an API that Google would refuse, and a role in both `iam` and `members`, and a bucket granted to `allUsers` or
`allAuthenticatedUsers` in any role that gives no reason.

## The verbs

All run as your own `gcloud` login (a short-lived token handed to OpenTofu), never a key.

```sh
./saytw generate       # tofu/main.tf.json from the state
./saytw lint           # cue vet, cue fmt, tofu validate
./saytw verify@infra   # the plan: read-only, exit 2 when applying would change something
INFRA_PLAN_SHA256=<digest> ./saytw release@infra  # applies the plan of that digest, and nothing else
```

`verify@infra` vets the whole state (`cue vet -c`, which an export alone skips), exports it
afresh and plans into a scratch file of its own (`saved-plan make`, [`plan.nu`](plan.nu)). It
reads that plan with `tofu show -json`, and keeps it as `tofu/plan-<sha256>.tfplan` (mode 600)
only when it reads as a plan and deletes nothing, printing `plan sha256 <digest>`; on any failure
only its own scratch file is removed, so a failed verify leaves nothing to release and never
touches a plan another verify kept. A plan that deletes anything is refused unless
`INFRA_ALLOW_DESTROY=1` (exactly) is set for that run: a resource dropped from the state is not a
reason to delete it from the project. `release@infra` needs `INFRA_PLAN_SHA256`, the digest
`verify@infra` printed for the plan you read:

```sh
INFRA_PLAN_SHA256=<digest> ./saytw release@infra
```

It claims that plan by renaming it (so a second release finds none), hashes it again and refuses
a mismatch, reads it again by the same rule, applies it, and removes only the file it claimed. A
release of an older digest cannot delete a newer plan. Declared accounts, repositories, secrets and
buckets also carry `prevent_destroy`. A secret's `file` is added as a new version before the old
one is left behind, and a service reads that version, so a change to the file rolls a new
revision.

After an interrupted `verify@infra` or `release@infra`, look for what it may have left:
`find -H "${TMPDIR:-/tmp}" tofu -maxdepth 1 \( -name 'infra-plan.*' -o -name 'scratch-*.tfplan' -o -name '*.tfplan.claim-*' \) -ls`. A plan's changes
can hold secret values. First check that no verify or release is still running in that folder: a
`.claim-*` file belongs to a release that may be applying, and a `scratch-*` file to a verify that
may be planning. Ask before deleting any of them. The folder's `infra-check` plan is removed on
Ctrl-C and on SIGTERM, SIGHUP, SIGQUIT and SIGPIPE, never on SIGKILL or a power cut; the other two are
files of the verbs' own (`infra/plan.nu`), which they remove only when they finish or fail.

A resource that leaves this state but stays live is forgotten, not deleted: `state.forget` names
its address (`type.name`, a `for_each` resource whole) and why, and the export writes a `removed`
block with `destroy = false`. The plan shows it as forget, never as delete, so `verify@infra` lets
it through; the apply drops it from OpenTofu's state and leaves it in its project. The entry can go
once applied: a removed block whose address is in no state does nothing.

## Checks

```sh
./saytw --script tools.nu cue vet -c ./infra
./saytw --script tools.nu cue vet -c ./examples/infra
./saytw --script tools.nu cue vet -c -t module=example.com/infra@v0 -t bucket=my-org-infra-tfstate -t project=my-admin-project ./infra/export
./saytw --script tools.nu nu infra/test.nu     # the saved-plan lifecycle (plan_test.nu), then each plan exported in its own folder, tofu init and validate
```
