# node

The release of a pronto app onto the Contabo node's k3s: upstream pronto's manifests (the version the app
pins, bonisoft3/pronto's CUE module v1.5.1, v1.7.0, v1.10.1, v1.11.1, v1.14.1, v1.15.1, v1.16.1, v1.17.1, v1.18.1, v1.19.9, v1.20.1, v1.21.1, v1.22.0 to v1.28.3, v1.31.2, v1.32.1, v1.34.1 and v1.36.1 (module v1.29.0 names tool 1.28.2, module v1.32.0 names 1.31.1, module v1.34.0 names 1.33.0 and module v1.36.0 names 1.35.0, whose releases are the old ones or unchecked: never pin them), and the runtime tools of `validated_pins`: an app's mise pins the tool its module's distribution config names, one release behind, so v1.7.0 runs under tool 1.6.0, v1.10.1 under 1.10.0, v1.11.1 under 1.11.0, v1.14.1 under 1.14.0 and v1.15.1 under 1.15.0, v1.16.1 under 1.16.0, v1.17.1 under 1.17.0, and v1.18.1 under 1.18.0; module v1.15.0 names 1.14.0, the previous runtime, so it can never match its own and apps pin v1.15.1), patched and released by an engine that lives in this repository,
images built on the node's own buildkitd and pushed to the node's own registry, which the node pulls from.
No kind, no second cluster, no Cloud Build, no Artifact Registry, no gcloud.

## The node release engine

The Cluster's image does not move with the app's database files (PRONTO-615, as PRONTO-537 for Bonk Chess's gcp
path): CloudNativePG recreates an instance for any change to `imageName`, and the database image carries the app's
SQL (and the `.bayt` files its stage copies) for the schema Jobs to replay, so its digest moves with most releases.
Where the database's Dockerfile stage only copies files onto a base pinned by digest (`database-base` in
`render.nu`: no RUN but mecha 0.78's own data directory, no ADD, no copy from another stage), the build copies that base into the node's registry as
`<app>-database-base:<postgres major>` (`crane copy`, digest unchanged) and `#Manifests` points the Cluster at it;
the Jobs keep the full image. A stage that adds anything, or a base not pinned, keeps the Cluster on the full
image. In Bayt's generated stage the app's SQL is a `COPY --parents` of relative `.sql` paths wherever the app keeps
them (its migrations, a `spec/` or a `sql/` folder); one source that is not a plain relative `.sql` path (a glob, a
`..`, a `.so`) keeps the full image. The first release after an app moves onto the base restarts the primary once.

`node/engine/` is the release of an app whose `release.cue` holds `Node: node.#Release`. It runs on the
Mac (a runner, release-cron), never on the node; kubectl reaches the node's API over an ssh tunnel it opens
and closes itself (`tunnel.nu`: a free local port and a kubeconfig of each release's own, so releases running
at once share nothing; one BatchMode login, never retried, because a failed login gets the Mac banned by the
node's CrowdSec). The same ssh process carries two more forwards, to the node's operator buildkitd
(`127.0.0.1:1234`) and its registry (`127.0.0.1:5000`). The registry goes to a free local port, never to 5000, which macOS's
AirPlay receiver holds. The buildkitd has no authentication, so another process on the Mac must not reach it: its forward is a
unix socket (mode 0600) in a 0700 folder of the release's own, which keeps out the Mac's other users and whatever speaks only TCP (a process of the same user, another runner's job, can still dial it: that needs a separate account), under `RUNNER_TEMP` or the system's temp folder, which the buildx
`remote` driver dials as `unix://` and which goes with the tunnel; the socket's path must fit a unix socket's 103 bytes and the folder's path holds no `:` or `%` (ssh splits a forward on the one and expands the other); a SIGTERM or SIGKILL of the engine leaves its ssh, log and folder until ssh ends. The API
(TLS, client credentials) and the registry (crane has no unix socket transport) stay on ports: a local process at the registry cannot
change what a release deploys (the digests of its own build, unless an app's Dockerfile builds FROM a movable tag in that registry), but can read every image, delete one (a later pull of it fails) and move tags;
closing that needs registry authentication.

The app pins in its mise the tools the engine runs: `kubectl`, `docker` (the CLI, never a
daemon) with its compose plugin (`github:docker/compose` with `bin: "docker-compose"`, linked into a docker config of the call's own), `buildx` (`github:docker/buildx` 0.39.1 with `bin: "docker-buildx"`; run against the node's buildkit v0.29 it loads aprende's 7,933-path context and builds database, crud, electric and auth with the digests 0.33.0 gave. Not older than 0.39.1 once Go 1.27 builds it: buildx sends a Dockerfile's COPY sources as gRPC header values, one per path, and Go 1.27's net/http refuses more than 500 of them, fixed in 0.39.1, so Homebrew's 0.38.0 and the official 0.39.0 lose the session with `PROTOCOL_ERROR` or `431`; 0.33.0, built with Go 1.25, also works; the engine takes the buildx whose folder is first on the PATH, so the pin wins over Homebrew's), `sops` (when it has a SOPS file) and
`crane` (a release that builds, or `--check --build`). The preflight fails at once on a missing one,
and on a pronto runtime that is not in `validated_pins` (runtime.nu, held by contract_test.nu). An existing
namespace the release did not label (`pronto.dev/release=<app>`) is refused, `--adopt` takes it (and then applies every object
server-side with `--force-conflicts`, as field manager `pronto-release`, so the fields another manager set, the old engine's or a
hand's, are the release's; without `--adopt` the apply is the plain one); `--delete` never takes one.

Write it into an app, byte for byte, with:

```
<this repo>/bin/pronto-node --engine [--release-rule] <app-dir>...
```

which writes `node/{release,render,runtime,build,tunnel,push,registry,rollback,restore,layout}.nu` (layout.nu is `common/layout.nu`, a symlink here as build.nu is: where pronto wrote the door's Caddyfile, on either layout, for push.nu's door check) and `node/schema/node.cue` into
each app.

The release rule is separate and opt-in (PRONTO-1891: the rule takes over `./saytw release@k8s`, so an app that releases to the node
another way, as Bonk Chess does through release-cron until P5-H, must not get it from a regeneration). `--release-rule`, which may stand anywhere after `--engine`, merges a
`release@k8s` rule into the app's `.say.json`. An app that keeps the rule in its own hand-kept `.say.yaml` (pronto's `.say.json` is
generated, so a rule written there would be dropped, and from sayt 0.52 a rule of the `.say.yaml` overrides one of the same name in the `.say.json`)
records the opt-in there (PRONTO-1893): `bin/pronto-node --engine` never rewrites that file or writes a second copy into `.say.json`. It compares the
`deploy-node` rule it finds with the engine's and, when they differ, fails before writing anything and prints the rule to put there.
Without the flag an app's `.say.json` is not touched, and a stale rule held only there is not checked.

The rule has priority -1 and stop, the same mechanism as the gcp engine, so it runs before the runtime's own `k8s` rule and stops it. Its key is
`deploy-node` because sayt sorts equal priorities by key, and upstream 1.28's `deployment-k8s` (also -1, stop) must come after it.
verify@k8s is the runtime's own: it checks the app's public address (from upstream 1.32 the k8s deployment's `domain` in config.json), which must equal
the host the release serves, Node.hosts.production (a tenant's host for a tenant): a release refuses otherwise.

`build.nu` is `gcp/engine/build.nu`
(a symlink here; the node engine reads only its `stamp`), two copies to compare. To change the engine: change `node/engine/`
here, merge it, then in the app's repository move the pin to that merge and run `bin/pronto-node --engine`
on every app that holds it, in one pull request.

### What an app writes

```cue
Node: node.#Release & {
	name:    "aprende"
	preview: _preview                       // -t preview=<name>, set by the engine
	context: "contabo2"
	api: {ssh: "user@node"}                 // a tunnel of the release's own to the node's 127.0.0.1:6443
	hosts: production: "aprende.bsoneca.com"
	hooks: afterJobs: [["deno", "run", "node-release/restate.ts"]]
}
App: k8s.#ReleaseSpec & {name: "aprende", render: enabled: false, gateway: {host: Node.host, tls: enabled: false}}
nodeManifests: (node.#Manifests & {
	app: App, release: Node
	upstream: (k8s.#BuildManifests & {release: App, env: Node.environment}).objects
}).objects
```

An app writes no registry: `build` in the schema defaults to the node's (`127.0.0.1:5000`, as the node's k3s and
buildkitd name it, which `registries.yaml` already mirrors), so every image is `127.0.0.1:5000/<app>-<svc>:<tag>@sha256:...`.

`node/schema/node.cue` imports nothing of upstream: the app renders upstream's objects itself and hands them to
`#Manifests`, which patches them (the Namespace's `pronto.dev/release` label, the Cluster's Barman Cloud plugin
in production, and its `imageName`: the database's base image where the release pushed one, below), adds to them (a tenant's quota and LimitRange, backups' ObjectStore and ScheduledBackup,
production only) and refuses them, as the `violations` field and an error in `objects`: a kind no operator
serves (`#Served`, per operator version), a cluster-scoped object, another namespace, a Job outside `jobOrder`,
a Gateway for another host, an image that is neither in the registry nor pinned by digest.

Replicas and the database are patches over upstream's objects, each present only where the app sets the field (an app
that sets none gets upstream's render as it is, which the contract test holds):

- `replicas` / `previewReplicas`: the pod count of every Deployment but a single writer's (upstream's `Recreate`
  strategy, and Electric, which holds one replication slot and advisory lock per database); `scale: "<app>-caddy":
  {replicas, preview}` for the one named (upstream's full name; an unknown name, and `<app>-electric`, are refused). A preview without a number keeps upstream's one pod.
- `daprProbes: {liveness, readiness}: {period, timeout, threshold}`: the Dapr sidecar's probes, as pod annotations on every
  Deployment that joins the mesh (a tenant's pods are left alone). Dapr's own fail on a node whose load outruns its cores.
- `probes: {enabled, readiness, liveness}: {period, timeout, threshold}` (`enabled` false until an app sets it, PRONTO-1982; readiness 5 s, 3 s, 3; liveness 10 s, 5 s, 3 and `grace` 10 s; PRONTO-4900): with `enabled` the timing of the readiness and liveness probes of every container of
  upstream's Deployments that has them (off, they are exactly upstream's, and `containerProbes` is refused). A timeout is raised to the one here where it is lower (a patient probe's own longer one stays), a period or threshold upstream left unset is filled, and upstream's
  handler is kept. A pod leaves its Service after about `max(period, timeout)` x (`threshold` - 1) + `timeout` seconds of misses at the soonest and `period` + that at the latest (probes come every `period`, or every `timeout` when a probe takes longer). A failed liveness probe first sends SIGTERM, which a hung process ignores, and the kubelet then
  waits the grace before it kills the container: the probe's own `terminationGracePeriodSeconds` (`grace`; the kubelet uses it as it is, the engine renders it never longer than the pod's own, which a normal
  rollout keeps). The kill runs the container's preStop hook first and takes its time off the grace, then gives the stop at least 2 s: with no preStop, SIGTERM comes at once and the kill `grace` seconds later;
  with a preStop sleep at least as long as the grace (the engine's Dapr drain on a meshed service), the container keeps sleeping until the grace ends, gets SIGTERM only then and is killed 2 s later, so a slow
  process, not a hung one, has 2 s to finish. A hung container restarts after `max(period, timeout)` x (`threshold` - 1) + `timeout` + `grace` seconds at the soonest and `period` + that at the latest
  (with the defaults 35 to 45 s, and 37 to 47 s with such a sleep; without the probe's grace it would be
  that plus the pod's whole grace period). A readiness probe whose final timeout is not below its final period is a violation, unless upstream's own probe is so and nothing here changed it.
- `containerProbes: <container>: {readiness?, liveness?}`: one container's own `period`, `timeout` and `threshold` (and `grace` for liveness), which beat upstream's and `probes`; and, for a container with no
  liveness probe, the handler of one (`liveness: {httpGet: {path, port}}` or `{tcpSocket: {port}}`, one of them). The engine adds no liveness probe of its own: an app names one only where its handler answers
  while the process is up and reads no database or other service, so that a stall of one of them restarts none. A name that is no container of the render, a tuning of a probe the container does not have, and a handler
  for a container that has a liveness probe already are violations, except that an `httpGet` may replace upstream's `tcpSocket` liveness handler (auth's): a frozen process still accepts TCP connections, so a `tcpSocket` probe
  (readiness or liveness) never detects a hang, and a pod it checks only so stays Ready and is never restarted. The app's own services are checked by TCP alone unless they name a `health` path (an HTTP readiness probe, which
  takes a hung pod out of its Service but does not restart it: name a liveness handler too). For auth, whose probes are `tcpSocket`, a handler that answers from the process alone is `GET /auth/oidc` (200 with the providers' list, no database; mecha's auth answers 404 on `/live`, which would restart the container every few minutes). `node/probe_drill.nu` freezes a pod's process and times the readiness and the restart against these numbers.
- `startupProbe: {period, timeout, threshold}` (5 s, 5 s, 30: 150 s, under the 180 s `waits.rollout`, so a container that never starts is restarted before the rollout wait ends): a startup probe on every container of upstream's
  Deployments that has a liveness probe and no startup probe (a readiness-only container is never killed by a probe, and stays so), asking the same handler, so liveness and readiness
  begin once the container listens. A container starved of CPU (Caddy, Electric) takes about a minute to start on a loaded node,
  longer than upstream's liveness window (about 35 s), and was killed before it listened (PRONTO-3647). `<app>-electric` is also
  rendered with the `Recreate` strategy: a rolling update starts the new pod beside the old, which holds Electric's lock.
- `previewYield`: a preview yields to production on the node they share. Its pods run under a PriorityClass (default
  name `pronto-preview`, value -1000 always, never preempting) that the engine applies before the preview's objects; each container's CPU
  request and limit are the preview's (`requests.cpu` 25m, `limits.cpu` 300m) and a container with no memory request gets
  one; the database Cluster (where the app sets `database`) gets the class and `database.requests`/`database.limits` where `containerResources.postgres` is
  not set. `database.previewInstances` sets a preview's instances (the kill rehearsal needs one standby, not a quorum).
  Production's objects are untouched.
- `containerResources: <container>: {requests, limits}`: the fields named replace upstream's in that container, in
  every Deployment that has one; `postgres` is the database's own (and needs `database`, even `{}`).
- `crudPool` (default 32) is crud's `PGRST_DB_POOL`, appended after the container's own variables (upstream's render sets none, so crud ran PostgREST's
  default of 10): `componentEnv` may not name it, and a pool past three quarters of `database.parameters.max_connections` (upstream's 200), counting a
  rollout's surge pod(s) with the crud replicas, in production and in previews, is refused (PRONTO-3734).
- `database: {instances, storage, parameters, synchronous, smartShutdown, enablePDB, haSlots, stopElectric, primaryLease, logins, backup}`:
  the CloudNativePG Cluster's instances, volume (with a WAL cap per slot of a quarter of it), Postgres parameters,
  synchronous replication, PodDisruptionBudget and slots; with standbys a switchover, not a restart, moves the
  primary, which waits at most `switchoverDelay` 120 s (written with standbys; CloudNativePG's default is 3600 s) for the old one to stop. The stop settings (`smartShutdown`, with `stopDelay` 120) are written only where named or with standbys, so
  a bare `database: {}` leaves CloudNativePG's defaults and restarts nothing; `haSlots: false` is written with standbys.
  `stopElectric: true` makes a release that restarts the database or rolls its pod (a new image, a parameter that differs, another effective `stopDelay`: naming or removing `smartShutdown` writes or removes it, and CloudNativePG recreates the pod for the grace it copies there; or a change of the Cluster's `projectedVolumeTemplate`, `env` or `envFrom`, which it copies into the pod too, or of its `plugins` where the backup plugin (`barman-cloud.cloudnative-pg.io`) is added, removed, enabled or disabled, or gains or loses its `barmanObjectName` (its own, or that of the external cluster `replica.source` names), as adding the backup plugin does) stop Electric first: a fast shutdown waits for every walsender, and the logical one Electric holds does not finish while Electric stays connected, so the stop lasts as long as the Pod's grace (`stopDelay`: 1800 s, or 120 s where `smartShutdown` is named or there are standbys) and then ends in an immediate shutdown and a crash recovery; CloudNativePG has no hook that ends a walsender first. The release scales `<name>-electric` to 0 before the Cluster is written (its replicas recorded in the `pronto.dev/quiesced-replicas` annotation, as `quiesce` does; it waits for the pods to go, at most `quiesce.seconds`), and puts it back when the primary is ready on the new image (not waiting for the standbys; where no image changes, when every instance runs the new configuration); any failure puts it back, and so does the next release or `--unquiesce` after one that died. After an in-place restart (one instance) Electric keeps its replication slot and resumes from it; after a switchover the logical slot is on the old primary unless failover-slot sync is on, so Electric starts over from a new one. Not named (the default), the release does not touch Electric.
  What it does not cover: a restart CloudNativePG starts on its own (a node drain, an operator upgrade), and a change that rolls the pods with no new image, no parameter that differs, no other effective `stopDelay` and no change of the Cluster's plugins, projected volume or environment, such as `resources`, `affinity`, `priorityClassName` or a removed parameter: those do not stop Electric and can still hang as before. Of the backup plugin only what reaches the pod is judged: the pod does not carry the store's name, so naming another store (`barmanObjectName`) recreates no pod and does not stop Electric, but a store whose own sidecar settings differ (the ObjectStore's `instanceSidecarConfiguration` env and resources, and its `endpointCA`, a volume and its mount) does recreate it, and that is not noticed (CloudNativePG 1.30.1 does not compare a container's args, so extra args and the log level roll nothing). Another plugin's change is not noticed either. The variables CloudNativePG gives the postgres container itself (`PG*`, `CNPG_*`, `POD_NAME`, `NAMESPACE`, `CLUSTER_NAME`, `PSQL_HISTORY`, `TMPDIR`) are left out when a pod's environment is compared with the Cluster's. It refuses all of them in `env` but `PSQL_HISTORY` and `TMPDIR`, so a release that changes only those two stops Electric but does not wait for the recreated pod: Electric can come back before the pod rolls, and then hold its shutdown as before. A field dropped inside an `env` or `envFrom` entry that stays (the `prefix` of an `envFrom` source, the `value` of a variable) is not noticed: only what the render names is compared, so CloudNativePG recreates the pod and Electric may not be stopped. Write a `resourceFieldRef.divisor` in `env` in its canonical form (`"1"`, not `"1000m"`): the pod carries the canonical one, so any other makes the pod look outdated for good, and a release that stops Electric runs out its wait. A retry after an interrupted release is judged from the pods by a terminating pod, a grace, the projected volume, the environment and the backup plugin's sidecar. (A `smartShutdown` timeout changed to another value with `stopDelay` unchanged rolls nothing.)
  Where no image changes, the release waits for every instance to run the new configuration (a new configuration hash where a parameter changed; a `stopDelay` change alone loads none) and for each instance pod to be one CloudNativePG recreated (its grace equals the new `stopDelay`, it is not terminating, and it has the live Cluster's projected volume, environment and backup sidecar; a pod that already matches is not waited for, so taking back a change no pod received passes at once) before it puts Electric back; on a cluster that is unhealthy for another reason (a standby rebuilding, say) that wait fails the release, with Electric back at its replicas and the parameters applied. A release killed part-way leaves Electric at 0 until the next release or `--unquiesce`, and the replication slot keeps WAL while Electric is away: name `storage` or `slotWalKeepMB` with `stopElectric`, or `max_slot_wal_keep_size` is not bounded. A tenant's release refuses the field.
  `primaryLease: {leaseDurationSeconds, renewDeadlineSeconds, retryPeriodSeconds}` sets the timings of the primary's Lease (CloudNativePG's `spec.primaryLease`; its own are 15, 10 and 2). It is written only where named, all three together, so a database that names none renders exactly as before. Longer timings tolerate a slow API server and renew the Lease less often (each renewal is a write to the cluster's datastore), but a primary lost without releasing its Lease is replaced after `leaseDurationSeconds`, not 15 s. A running primary reads them when it acquires the Lease, so it takes them after its pod next restarts. Values CloudNativePG would refuse (`leaseDurationSeconds` > `renewDeadlineSeconds` > 1.2 x `retryPeriodSeconds`) are refused at render. A tenant app's database cannot set it: the node's tenant checks and admission policy refuse the field.
  A login named for one of upstream's roles (postgres, streaming_replica, electric, authenticator) is refused. A `logins` entry is a managed role with a generated password in a Secret of its own
  (`<app>-<login>-db`, which also carries the `url` a service reads). `backup` is `backups` (one emitter, `#Backups`).
  The release waits for the primary (`waits.primary`; a failure puts the old image back, unless it is the image the database already had, and then waits for the old image again, up to `waits.primary` more plus an old pod's stop, so the release can take twice `waits.primary` to fail; the error says whether the database came back), then for every instance
  ready on the image (`waits.standbys`; a failure stops the release but leaves the image: the primary is serving).

The app's own services, the blob plane and the metrics export are Deployments the engine adds beside upstream's (PRONTO-740 PP3):

- `services: <name>: {port, env, secrets, files, seed, metrics, clock, database, singleWriter, jail, google, egress, scratch}`: a compose service of the app that
  upstream does not render (billing, a collector, a flag server), built and pushed with the cluster's images, a Deployment
  `<app>-<name>` and a Service `<name>` in the mesh (Dapr app-id `<name>`, the shared Configuration, probes on its port). Its
  environment is the `env` stated, whole (compose's is not read), plus `PORT`, `SERVICE_JWT` (the service role's token, from
  `<app>-service-token`, which the release signs when any service is declared) and `ORIGIN` (the release's public origin unless
  `env` names it). `secrets: {VAR: <Secret>}` reads each variable from that Secret under its own name (it must be in the SOPS file
  or already in the namespace: the preflight refuses the release when it is neither). `files: {<dir>: <ConfigMap>}` mounts a
  ConfigMap read-only; `seed: {<ConfigMap>: <file of the app>}` makes a missing one from that file, once, on the release that
  finds it missing (a release never writes over one that exists). `clusterCa: <dir>` mounts the cluster's CA bundle (the ConfigMap `kube-root-ca.crt` of every namespace) read-only there as `ca.crt`; `kubeToken` defaults to true (Kubernetes' default); `kubeToken: false` sets `automountServiceAccountToken: false` on the pod, turning the token off. `health: <path>` makes the readiness probe an HTTP GET of that path on the service's port instead of a TCP connect (the startup probe stays one); without it the probe is unchanged. Without either field the pod renders as before, and a tenant's release may set either. `metrics: {port, path}` is scraped by the node's
  VictoriaMetrics and the metrics export; `replaces: [<name>...]` (a release field) leaves out upstream's Deployment `<app>-<name>`, Service `<name>`, PersistentVolumeClaim and PodDisruptionBudget `<app>-<name>` for each name, for the ticker, rclone-s3 or imgproxy that `services` or `blobs` state instead; only `ticker`, `rclone-s3` and `imgproxy` are names (a core Service such as `database` or `crud` is refused); a name `services` and `blobs` do not emit, or a tenant's release, is refused, and any other duplicate is still refused. The object names use the release's name, so they match in a preview too (its namespace differs, not its names). The engine never prunes: the release that first replaces a name lists the already-live upstream objects in `retire`, which are names the release no longer renders (a `retire` entry that names an object the release renders is refused). `clock: {schedule, path}` is a CronJob POSTing to the service with the token (the
  pinned curl image); `database: {login, env}` reads the URL of one of `database.logins` into `env` and opens the database to
  it; `singleWriter` is a `Recreate` Deployment that the default replicas leave at one. A policy of the services' own admits the
  door and the mesh on their ports, the node's scrapers on the metrics ports, and the internet on 443 (a broker).
  `scale: "<app>-<name>"` and `containerResources: <name>` take their names. A name that upstream's render has (a Deployment or a
  Service), or two services emitting one object, is refused, and so is a login the app does not declare. For a pod like Studio's
  builder: `jail` runs it in a user namespace of its own (`hostUsers: false`) with an unmasked `/proc` and AppArmor and seccomp
  unconfined, which bubblewrap needs on a node that restricts user namespaces; `google: {provider, serviceAccount, audience}` runs
  it as the service account `<app>-<name>`, its token projected for the audience at `/var/run/secrets/gcp/token`, to trade at the
  workload identity with no key; `egress: [{cidr, except, port}]` is a NetworkPolicy `<app>-<name>-egress` beside the services'
  (TCP, one rule each); `scratch: {<dir>: <size>}` is an `emptyDir` mounted at each directory, capped at its size.
- `blobs: {bucket, provider, serviceAccount}`: rclone serving the Cloud Storage bucket as S3 and imgproxy over it (the compose
  services `rclone-s3` and `imgproxy`, built), signed in through workload identity with no key (the token of the service account
  `<app>-blobs`, traded at the pool's `provider`).
- `metricsExport: {project, provider, serviceAccount}`: an OpenTelemetry collector scraping each service's `metrics` port into
  Managed Service for Prometheus, signed in the same way (`<app>-metrics-export`). The collector's and the clock's images are
  the engine's own constants, pinned by digest and pulled from where they are published (`#External`); every other image is
  the registry's and pinned.
- `doorEgress: true` (default false): a NetworkPolicy `<app>-caddy-egress` that lets the door's caddy pods, alone, reach TCP 443 on the
  internet (`0.0.0.0/0` but 10/8, 172.16/12, 192.168/16 and 169.254/16), for a door that proxies https upstreams past the cluster (Bonk
  Chess's umami and errors hosts): upstream's caddy policy has no egress past the cluster. The schema has no list of the door's upstreams,
  so it is a flag. A tenant's release that sets it is refused.

A service's `clock` is the CronJob `<app>-<name>-clock` until its `deployment` is set, and then the Deployment of that name (PRONTO-3841; `clock.deployment`, off until an app sets it, PRONTO-1982): one pod, Recreate, that sleeps to the next tick of its
`schedule` (every minute, or every N minutes for an N that divides the hour, on the UTC clock), reads the service token from the mounted
Secret `<app>-service-token` at each tick (so a rotated key reaches it without a restart) and POSTs `path` once with `curl -m 50`. A
poke that fails is logged and not retried, and a tick it missed (a restart, a poke that ran long) is not caught up, as a CronJob's was;
it never has two pokes in flight. It carries small requests (5m, 8Mi) and no Dapr sidecar. The release waits for its rollout.

*The way back (`clock.deployment` turned off again).* A release whose service has `clock` with `deployment` off, and whose Deployment `<app>-<name>-clock` is still there from a release that had it on, does this at the start of step 6, before the other objects (`clock-back-start`): it drops the Deployment's quiesce annotation, takes the pod to 0 and waits until it is gone, then applies the CronJob running, never suspended. From that apply on one clock runs, whatever fails later, and a quiesce or `--unquiesce` cannot bring the pod back. At 14b, after every rollout and check, the Deployment at 0 is deleted (`clock-drop`). The cost is a gap with no poke, about the time of the scale-down and the apply. A step that fails before the apply puts the pod back to 1 only when the CronJob is read and found absent or suspended; a CronJob that runs is left as the one clock; when the objects cannot be read or the Lease is lost the error says the state is unknown and nothing more is touched, and only a pod that cannot be put back says NO CLOCK RUNS (`kubectl -n <namespace> scale deployment/<app>-<name>-clock --replicas=1`, or a release again). A Deployment that was never there leaves the CronJob as it is, so one paused by hand stays paused. No `retire` entry is needed, and one that names the CronJob the release renders is refused. At 14b the Deployment is deleted only when its CronJob is read and found running; a CronJob that is gone or suspended by then keeps the Deployment, and the pod is put back to 1. The CronJob pokes the service's path and port of *this* release from step 6 on, while the service itself rolls at step 12, so a tick in between meets the old pods; and a release that fails after step 6 does not put the earlier CronJob back (it stays, with the Deployment at 0, and a release again deletes the Deployment). After a release is killed in the gap (the pod at 0 and no CronJob yet), a next release that stops before step 6 leaves no clock until a release goes through: `kubectl -n <namespace> scale deployment/<app>-<name>-clock --replicas=1` puts the pod back. On an app's first-ever clock the CronJob is applied before the service-token Secret (step 11), so the ticks before step 11 can fail; the next one runs.

*A release that fails at 14b.* The record of the release (the ConfigMap `pronto-release`) is the last write, at step 15, after the clock's hand-over or way back. A hand-over, or the delete of the way back, that fails at 14b therefore leaves the new Deployments live while the record still names the commit before: `sha` and `images` are the old ones and `verified` is empty (it is emptied before the first write that changes what serves), so cd does not take the new commit as released. The error names which clock runs. To see the difference, read the record and the images the Deployments run, and compare them:

```sh
kubectl -n <namespace> get configmap pronto-release -o jsonpath='{.data.sha}{"  verified=["}{.data.verified}{"]\n"}{.data.images}{"\n"}'
kubectl -n <namespace> get deployments -o jsonpath='{range .items[*]}{.metadata.name}{"  "}{.spec.template.spec.containers[0].image}{"\n"}{end}'
```

The release again finishes the step and writes the record; nothing else needs to be done by hand, except the resume the error may print.

*Handover from an earlier engine's CronJob.* A release that finds the CronJob `<app>-<name>-clock` first reads it and the pod: a clock whose pod is
available and whose CronJob is suspended (a handover killed after the scale-up) is finished, not undone: the CronJob stays suspended, the pod is left running, and
the CronJob is deleted at 14b. Every other clock is held right after a leftover quiesce is put back and before anything can stop the release (`quiesce.when`, the dry run, the first write): its pod is scaled to 0 first (a pod that was asked for but is
not available counts as not running), then its CronJob is resumed if it was suspended, so a release that stops after that point, for any reason, leaves the earlier clock. A release that stops before it (the Lease, the leftover-quiesce restore, a failed read of the CronJob or the pod) changes nothing here: after a handover killed after the suspend, resume by hand, only when no release is running, first scaling the pod to 0 with `kubectl -n <namespace> scale deployment/<app>-<name>-clock --replicas=0` and then with `kubectl -n <namespace> patch cronjob.batch <app>-<name>-clock --type merge -p '{"spec":{"suspend":false}}'` (only with the pod at 0). Every clock is tried (the scale-down is retried as a revert's is); the failures are listed together, with the clocks that may have none running. The Deployment is
applied at 0 replicas (the pod never starts beside the CronJob). At 14b, after every rollout and check, each held clock is handed over: suspend the CronJob, let
a poke in flight finish (up to 70 s), scale the pod to 1, wait for its rollout, delete the CronJob; if a `retire` entry already deleted the CronJob, only the scale-up
and the wait are done. The namespace Lease is renewed before every step and before the delete; when it is lost nothing more is written and nothing is put back. A
step that fails scales the pod back to 0 (retried three times) and only when that worked resumes the CronJob, and the error says which clock runs; if the scale-down
cannot be done the CronJob is left suspended (the pod may run: read both), and if the resume cannot be done it says NO CLOCK RUNS and how to resume. If only the
delete fails, the pod runs and the CronJob stays suspended: one clock. A release that fails before 14b deletes the Deployment it created (rollback.nu) and leaves
the CronJob running. A tick or two is missed in a handover, as in a restart. On the handover release a quiesce that names the clock's Deployment does not stop
the CronJob, which keeps poking until 14b. `scale` may not name a clock (one pod).

*Going back to a release from before this change.* That release's engine applies the CronJob again and knows nothing of the Deployment, which it never prunes:
both poke, once a tick each (the handlers are idempotent, and nothing stops the two overlapping). Its apply never sets `spec.suspend`, so a CronJob left suspended by
a handover stays suspended. Read both: `kubectl -n <namespace> get cronjob,deployment | grep clock` and `kubectl -n <namespace> get cronjob.batch <app>-<name>-clock
-o jsonpath='{.spec.suspend}'`; two POSTs of the service's path each interval in its log (both send `caller=k8s-cronjob`) say both run. If the old release is to
stay: first `kubectl -n <namespace> patch cronjob.batch <app>-<name>-clock --type merge -p '{"spec":{"suspend":false}}'` and confirm it prints `false`, and only then
`kubectl -n <namespace> delete deployment <app>-<name>-clock` (deleting the pod first, with the CronJob suspended, leaves no clock). Going forward again makes the
handover above and needs nothing by hand.

Name the clock's Deployment in
`quiesce.deployments` to stop it, a poke in flight included (TERM ends the loop and its curl), with the writers during a flip. A tenant's
release sets no clock: it was a CronJob its publisher may not write, and as a standing pod it is not allowed to a tenant until the operator decides it.

After the Deployments the release waits for each of the services' rollouts and checks their sidecars. A service that leaves
`Node.services` leaves its objects behind until `retire` names them (a Deployment, Service, CronJob, ConfigMap, ServiceAccount or
NetworkPolicy). The metrics export scrapes through each Service, so a service with `metrics` runs one pod while it is set, and the
collector is a single writer (`scale` refuses it); a service's port is never one of its sidecar's (3500, 3501, 9090, 50001, 50002, 7777).

### The flow (`release.nu`)

**A rollout that does not finish** (`rollout-wait` in release.nu, PRONTO-4872): before anything is rolled back or deleted, the release reads what the Deployment's pods that are not ready say and prints it: the Deployment's and the pods' conditions, each container's state and last state, the pods' events and the node usage the metrics API answers (the load average is not read: the release has no shell on the node), the new ReplicaSet's pods first, those going away marked. Events are read before logs, so a log read that hangs costs the time bound but not the events. The reads take at most 60 s in all and 10 s each, an answer over 1 MiB is not read, and the evidence covers at most 4 pods, 6 containers and 8 events a pod; each answer is parsed on its own, so one that is broken is `NOT READ` and the rest goes on; a part that could not be read says `NOT READ` (no `python3`, which bounds each read, says so), a part the limits left out says so, and the closing line says `complete` only when none was missed. It never fails or skips the rollback and never replaces kubectl's own error. What the app wrote (a container's log, current and previous, and its termination message) is never printed: it goes, masked, to a file of mode 0600 in a folder of mode 0700 (`PRONTO_EVIDENCE_DIR`, else `~/.local/state/pronto-release/evidence`; `off` keeps nothing). The folder must be an absolute path that is not a symbolic link (a trailing `/` or `/.` is taken off first) and is the release user's own; the write has the same time bound as the reads, and a failed or stopped write leaves no partial file; each new file deletes the folder's own evidence files (`pronto-evidence-<namespace>-<what>-<yyyymmddThhmmss>-<pid>.log`, that prefix and no other name) older than 14 days and nothing else. A tenant's release, which runs in a pod, reads no log, keeps nothing, asks for no node usage (its publisher has no right to it) and says so. Every API message printed is masked (`mask-message`: lines joined, then `mask-credentials`, which hides from a sensitive name to the end of the line, a URL's userinfo with or without a scheme, and email addresses, errs toward hiding, and runs before a line is cut), and `##[` and `::` are broken up so the runner reads no command in it. **What the mask does not cover:** a secret that follows no sensitive name and has no recognised form (a short bare value, a value after `code=`, a secret in free prose), an encoded one under 40 characters (base64, URL-encoded), and a name it does not know; a URL with no `@`; a value encoded twice; a token wrapped into short pieces; and the lines of a multi-line value in the file, which is masked line by line, so a value on the line after its name is hidden only for the `name:`/`value:` pair of an environment dump. The names `auth`, `jwt` and `sig` are hidden only after `=` or `%3D`, as `_auth:`, or as a quoted JSON key whose value is a string, so that `container "auth": ... not found` stays readable; a secret, a token or a key is not hidden by whitespace and a quote after it, a password, a pwd or a token is. When a rule is in doubt, an API message an engineer needs stays readable and the app's own text goes to the private file. That is why the app's logs are kept in a private file and never printed, and why the file's contents are still the release user's to protect. Cases: `tests/rollout_evidence.cue`.

Upstream's own order (k8s/release.nu `main`), with the engine's extra steps marked: the app and the tunnel;
preflight (the operators' versions equal `#Operators`, the CRDs, GatewayClass `eg` Accepted, the backups'
Secret; the node's builder and registry running and answering through the tunnel); build (`push.nu`, below); the release data (upstream's own helpers,
`runtime.nu`) and CUE's render, validated before any OIDC client is registered (the data and render carry each client as `origin`, over the settings as upstream's `brokeredSettings` shapes them; the clients are then registered, once, after the server's dry run of that render and before the first write of its objects (the Namespace and the Lease come first), so a release stopped by the live reads, the lease, `quiesce.when` or the dry run registers none; the render over their ids must equal the validated one but for those ids, or nothing is applied; PRONTO-1823); the Namespace, then a server dry run of the rest, which stops the release
on a rejection; SOPS Secrets and the OIDC Secret (extra); every object but the Deployments and Jobs; wait for
the database's primary on its image (below: a database whose image and parameters both change is applied in two steps); `quiesce` and `hooks.beforeJobs` (extra, below); the Jobs in `jobOrder` (the initdb Job, on a database it already built, replays upstream's 005 to 008 and then every raw migration of the app's `rawMigrations`, by name from `.pronto/check-inputs.json`: `Node.replays`, filled by `render.nu`, each idempotent by the rule; PRONTO-2251; its script is handed to the kubelet with every `$` doubled, since the kubelet reads `$$` in a command as `$` and upstream's `DO $$` reached psql as `DO $` from pronto 1.32 on, and a script upstream already doubled, bonisoft3/pronto#31, is undoubled first so it is never doubled twice: node.cue `#TuneInitdb`); a raw migration the app names in `Node.replaysAfterMigrate` (its release.cue; upstream's `rawMigrations` entry takes only name and src) is left out of that loop and replayed by the `postmigrate` Job (node.cue `#PostMigrateJob`: the initdb Job's image and environment, `set -euo pipefail` and the same replay loop, between migrate and restate), so it has the last word over what the migrate Job's `CREATE OR REPLACE FUNCTION` files reset; a name that is no declared raw migration is refused (PRONTO-740); `hooks.afterJobs` (extra); the database's roles
reconciled and the service token; the Deployments (crud always rolls; one whose pods read a Dapr Configuration, `dapr.io/config`, carries that Configuration's live uid and generation as `pronto.dev/dapr-config` on its pod template, so a Configuration that drifted and was put back by the release's own apply rolls the pods that started during the drift, and an unchanged one rolls nothing; a named Configuration the node does not have fails the release before the apply) and their rollouts; the Dapr sidecar of
every pod; `retire` (extra); the ConfigMap `pronto-release` with `sha` (extra, what release-cron's `serving`
reads). A failure at or after the objects puts back the quiesced Deployments' replicas, then, with `rollout undo`, only the Deployments whose revision
moved (`rollback.nu`), and only while the release still holds the namespace's `pronto-release` Lease (`nslease.nu`: one release of a namespace at a time, taken before the first write, at least 1800 s, and twice the longest single wait (a Job, five rollouts, the primary, the standbys, `quiesce.seconds`) plus five minutes, without a renewal (renewed after every bounded wait, each hook and before the record; a hook has no time limit, so one that runs longer than the duration loses the Lease) and it is a dead release's to take over; ages are read against this Mac's clock, so engines must agree to within seconds (NTP), a refusal names its holder; a release killed with -9 leaves it for that long, so wait it out; a tenant's publisher Role must allow get, create, update, patch and delete on it, or the release says so and goes without); the database and a restated seed are not rolled back. The last step prunes the node's
registry (`registry.nu`: the digests the cluster names are kept, the rest garbage-collected); a failure of it is
a warning, never a failed release, and its outcome is recorded in the ConfigMap `pronto-release` (`pruned`, and
`prune_error` when it failed).

### The build (`push.nu`)

`docker buildx bake --push` through a buildx `remote` builder at the node's operator buildkitd
(`pronto-buildkit/buildkitd`, rootless, on the node's loopback), which pushes to the node's registry from the
node: no Docker daemon runs on the Mac, and the builder, its docker config and the staged context belong to the
one release and go with it. The context is the app as git sees it (`git ls-files -co --exclude-standard`, no
`.certs/`, and no untracked file that looks like a secret: `*.dec.*`, `.env*`, `secrets*.yaml` that is not
`.enc.yaml`, `*.pem`, `*.key`), copied to a scratch folder, so ignored files and keys are never uploaded, but for the exact files the app's
`Node.build.include` names (what its `generate` writes and git ignores, and its Dockerfiles COPY: it fails when one is missing
or looks like a secret). Every image is tagged
`release` (a preview's name for a preview), and an unchanged service is a cache hit in the buildkitd, which
reproduces the same digest. Never the tenants' buildkitd (`pronto-buildkit-tenants`): that one is for untrusted
Dockerfiles and cannot reach the registry. The node's builder and registry are pronto's services, which a
release never creates or changes; the preflight refuses when either is down.

**What a release uploads (PRONTO-5258).** The buildkitd keeps the last context an app uploaded and takes only the files that differ in size, mode, owner,
link target or modification time (it never reads their content for that). The key it finds them under holds the staged folder's name, which is `app` for
every app, and buildx's node ID, so the engine keeps one random ID for each app (and one for each preview of it) in `$PRONTO_NODE_BUILD_HOME/upload-ids`
(`~/.cache/pronto-node-build/upload-ids` by default) and gives a release's buildx only that file, in a config folder of the release's own
(`BUILDX_CONFIG` is set by the engine, whatever the environment says): the credentials, the builders and the rest of the config belong to the release. An ID
is lent to one release at a time: it is taken out of the folder when the release starts and put back only when its build ended well, so a release that is cut
short (the buildkitd killed in the middle of an upload can leave what it saved under the key holding a new file with the old file's content hash) never lends
its ID again, and the next one uploads in full; a batch baked again after lost jobs changes the ID too. A missing, damaged or unwritable ID, and a staging that
could not set the files' times, mean a full upload and a line saying so, never a failed release. A tenant's build keeps no ID: it gets a new one, in a folder of
its own, every time. `build.builder: "local"` is not covered: its one persistent builder keeps one ID for every app on that Mac. Each staged file's time is made
from its content (`stage-context`, not in a tenant's build), so a checkout, a clone or a generate that rewrites a file with the same content does not send it again,
and a changed file of the same size is not missed (two different contents get the same second about once in 750 million). **Limit:** a generated Dockerfile that
COPYs context files straight into a folder its door serves (the hello-journeys example copies `robots.txt`, `sitemap.xml` and its docs into `/srv`) shows these times to browsers
(Last-Modified, ETag), and a time that looks old lets a browser keep the file without asking again; the apps' `served-source` stage `install`s served files without `-p`, so theirs
carry the time of the build.

### Building on the machine that releases (`Node.build.builder: "local"`)

The node's CPUs are few, and a build there competes with the cluster. An app that sets `Node: build: builder: "local"` (default `"node"`, which changes nothing) is built on the Mac instead:

- `push.nu build-local` bakes every service for the environment's platform (`linux/amd64`) on a persistent buildx `docker-container` builder, `pronto-node-build`, on the current docker context (created when missing, kept with its layer cache; the Mac needs a Docker daemon such as colima), with `SOURCE_DATE_EPOCH=0` and `--provenance=false`, each target written as an OCI archive (`output=type=oci`) and nothing pushed. The builder must offer the platform, or the release stops before anything else. The engine's pinned buildx is used through a docker config of its own (`$PRONTO_NODE_BUILD_HOME`, default `~/.cache/pronto-node-build`), which carries only the credential helpers of the user's config.
- The build runs before the tunnel opens and before the registry's lease is taken: a slow build holds neither. The tunnel carries the API and the registry alone (no buildkitd forward), and `--check` without `--build` builds nothing.
- `push.nu push-built` then pushes each archive with `crane push` through the tunnel's registry port (the way a tenant's build is pushed), with the lease held, under the same tags and the same lost-image check and restart-alone retry (PRONTO-1868) as the node's build, and answers the same `{svc: {tag, digest}}` record.

A local build is not byte-identical to the node's (another BuildKit, another host), so switching an app to `"local"` changes its image digests once and re-rolls its Deployments once; a later local build of an unchanged service reproduces its digest. The builder's BuildKit is pinned (`moby/buildkit:v0.29.0@sha256:0039c1d4...`, `push.nu`).

A tenant's build is not affected: it stays on the tenants' sandboxed buildkitd.

`--check` is the first steps with every write a server dry run and no build: an image is a placeholder digest.
`--check --build` builds and pushes for real under the tag `check` (it changes no object of the app's namespace, but it writes to the registry, takes and releases its Leases, and may restart the registry),
then dry-runs with the real digests: a builder's way to prove an app builds without releasing it. `--build`
alone is refused.
Where the namespace does not exist yet, the objects are asked in `default`. `--serving` prints `serving <sha> verified <sha> maintenance <ok|failed|pending|unknown>` from the namespace's `pronto-release` ConfigMap (the commit built, which is empty for a tree that was not a clean commit; the one cd marked verified with `--verified <sha>`, refused when the node now serves another; the last registry maintenance). `--access` reports where who may read and write what in the database differs from what the app's files build ("The access report", below). `--prune` runs only the registry maintenance and records its outcome, the retry of a release whose own failed (exit 0 done, exit 4 deferred and recorded `pending`, which is not a failure and is retried by the next run; a failure is an error), which an app's cd reads before it releases. `--delete` removes a preview's
namespace and refuses the release's.

`--schema-from <namespace>` (with `--preview`) starts the preview's database as the live one's schema without its rows. The
namespace must exist, not be a preview, and hold `<app>-db` with a primary (its release label is not asked: Bonk's never had one).
After the preview's primary is up and before the schema Jobs, the engine reads the live primary (roles beyond CloudNativePG's own,
`pg_dump --schema-only --no-publications --no-subscriptions` with owners and privileges, and the rows of the `pgroll` schema, so
`migrate` applies only what is new) and the live database's comment (`pronto initdb`, which `pg_dump --schema-only` does not carry and which upstream's initdb Job reads to know the schema is built) and applies all of it to the preview in one transaction, then annotates the preview's Cluster
`pronto.dev/schema-from`. A release that finds the annotation copies nothing; a database that has tables and no annotation is refused
(delete the preview first). The live namespace is only read.

A release's `origin` (`Node.origin`, `https://<host>` unless set; an `http` one is refused) is what its services' `ORIGIN` says: a
preview with a host of its own (`hosts.<preview>`, routed by the node's cloudflared, which terminates TLS) has an https origin, which a
passkey is bound to. The rc reached through a port-forward at `https://localhost:<port>` (release-cron's kill rehearsal) has the
page origin `https://localhost:<port>`, so it sets `Node.auth: {origin: "https://localhost:*", rpId: "localhost"}`, mecha's auth dev door,
which the auth Deployment gets as `WEBAUTHN_ORIGIN` and `WEBAUTHN_RP_ID`. The schema allows those two values and only on `preview: "rc"`;
production, any other preview and a tenant's release are refused (the schema, and again `auth-door` in release.nu, which takes only those two keys).
With the door on, caddy's `PRONTO_UPSTREAM_AUTH` is the auth Service (`auth:9999`) in place of Dapr's sidecar (`localhost:3500`), because Dapr's service invocation rewrites `Host` to the app's own address and auth reads the door's origin from it; caddy keeps the `Host` the page sent. With the door on, the rc signs in only through the port-forward: on `rc.bonkchess.com` itself passkeys fail, POSTs get 403 and Google sends a
localhost redirect, so release-cron's `google` probe of the public rc would still pass while sign-in there is off.

Not done yet, refused with a message: the airlock, `TRUSTED_JWKS`. A tenant's release is below.

**Events.** An app whose compose project runs `vector` (pronto's `meta.events`) is released with its Vector and the lake writer, from
pronto 1.20 (a pin below it has neither in its render, and the app is refused). The release data carries `events: {}` as upstream's own does, the
images of both are built, and upstream's objects pass as they are: Vector's Deployment (in the mesh), the lake's Service, NetworkPolicies and
the writer's volume claim `<app>-lake` (`<app>-lake` is the one volume claim the node serves, and only for an app that runs events; any other claim upstream renders is still refused, and a tenant publisher writes none, so a tenant's
release that runs events is refused). Step 12 waits as upstream's `rollouts` says (the engine calls it): Vector beside its Dapr sidecar, the lake writer
without one. Step 11 also waits for the managed role `lake` the writer logs in as. A claim that exists is never resized (the node's
local-path storage cannot): the preflight refuses a render that asks a live claim for another size, with nothing written.

### The door's Dapr API

The door (caddy) dials its own Dapr sidecar for every upstream, and Dapr answers its own API paths (`/v1.0/metadata`,
secrets, state, publish, shutdown) before it routes by `dapr-app-id`, so `https://<host>/crud/v1.0/metadata` would answer the
sidecar's JSON. The engine gives caddy a Configuration of its own, `<app>-caddy-invoke-only` (the app's plus
`api.allowed` for invocation alone, http and grpc), points the caddy Deployment's `dapr.io/config` at it, and leaves the
shared one to crud, auth and the rest, which need other APIs. After the rollouts the door check (`check-door`, `door-probes` in `release.nu`) asks the door for the Dapr API paths and fails the release (rolling the Deployments back) when
one reaches the sidecar or a service (a 200 with its metadata or a bare `ok`), when a guarded probe (every prefix of doorguard's `PREFIXES`) does not answer the
doorguard's own 404 (its body is `doorguard`, or empty from a door whose doorguard pin is older; PostgREST's `PGRST125` is neither), and when a probe cannot be asked: a curl failure, a timeout or any 5xx is a failure, never a warning. It does not
depend on DNS: it finds the Envoy Gateway data-plane Service of the release's Gateway (namespace `envoy-gateway-system`, labels
`gateway.envoyproxy.io/owning-gateway-name` and `-namespace`), runs `kubectl port-forward` to it on a free local port and asks
over plain HTTP with the public `Host`, the way the node's cloudflared dials it (the Gateway has no HTTPS listener). The
port-forward's pid is recorded and killed on every exit path. Only a preview with no public host of its own is skipped.

No public prefix reaches a Dapr API path at all (PRONTO-1307). The door's `/img` and `/blobs` handlers strip the prefix and proxy
the rest to the sidecar with a `dapr-app-id`, so `/img/v1.0/metadata` was a 500 from Dapr where the app runs no imgproxy. The
[doorguard](../doorguard/README.md) plugin splices a block into the app's `docker/Caddyfile` at generate time that answers 404 for
`/(crud|img|blobs|electric)/v1.0…` and `/v1.0-alpha1…` before any handler. The build only verifies it: a `docker/Caddyfile` without the
block, or with it only in a snippet a released door does not import (pronto 1.66's `(sources-development)`), fails the build (`verify-door-guard` in `push.nu`), naming the plugin. The door check asks `/img` and `/blobs` (and
`-alpha1`) and fails on anything but the door's own 404, a 5xx included. The Caddyfile is read where pronto's writer put it, `docker/Caddyfile` or, from
pronto 1.34, `.pronto/docker/Caddyfile` (`layout.nu`); an app that builds a door and has neither fails the build, closed (it passed unchecked before).

The door listens on loopback unless `PRONTO_DOOR_BIND` says otherwise (PRONTO-669). doorguard also puts `bind {$PRONTO_DOOR_BIND:127.0.0.1 [::1]}`
first in every site block of the Caddyfile, so a host stack (`launch`, `integrate@host`) is not readable from the LAN. A pod bound to
loopback is unreachable (its Service, probes and gateway dial the pod's address), so the engine sets `PRONTO_DOOR_BIND=0.0.0.0` on the
door's container, replacing any value upstream's Deployment has (`#AddUpstreams`), and `verify-door-guard` fails the build of a Caddyfile
with a site block that lacks the bind. A phone on the LAN testing a host stack opts in by setting `PRONTO_DOOR_BIND=0.0.0.0` by hand.

### Known risks

- A `RUN` step of a Dockerfile built on the operator's buildkitd runs without a process sandbox on the node's
  network, so it can reach the node's loopback, including the registry, which has no authentication: it could
  overwrite any image in it, other apps' included. Only trusted Dockerfiles (this repository's apps, reviewed by
  ci) are built there; untrusted ones belong to the tenants' buildkitd, which cannot reach the registry. Base
  images pinned by digest keep a compromised upstream out of it.
- The registry clean-up is held (`build.registry.collect`, schema/node.cue, `"held"`: not settable from an app's release.cue, and a release.cue that asks for `"on"` is refused). The registry is the node's, one for every app, so one setting held in
  the engine decides for all of them **once every app's engine copy is this version**: an older copy ignores the setting and still collects with `--delete-untagged`, so until every app's pin moves, the server's hold (a Lease every engine since the Lease clean-up reads) is what holds the registry, not this merge. **Keep that hold until every app is released with this engine and no rollback to an older pin is possible**: an app rolled back to a pin before the setting collects again the moment the hold is gone. While it is held a release's prune still writes the keep tags of the live images, then deletes no tag and no revision, collects nothing, restarts nothing (a restart an earlier collection owes stays owed) and says so,
  with the registry's size; the release finishes and records its maintenance `pending`, which the cd job treats as deferred and retries. Turning it on is a change of that one line with every app's engine pin moved together.
  The held clean-up does not look at uploads, so the uploads of dead pushes are no longer what stops a collection. `restart-alone` is not part of the clean-up: it still restarts the registry when a push finds a lost image
  (a stale blob cache), and a restart makes the registry purge its uploads older than its own limit (168 h by default), so it removes the dead ones only where the hold is in force.
- When it is on, the clean-up does not run `registry garbage-collect --delete-untagged`. That flag keeps the untagged children of a tagged multi-part image on distribution v3 (`unmarkReferencedManifest`; v2.8.x has no such step and deletes them),
  but it works out each repository's layer links to remove while it visits that repository, from what is marked so far. A revision that no tag of repository A reaches and that another repository marks (the same index, child or image tagged there)
  survives in A, and when A is visited first its config and layers answer 404 there while the manifest answers 200, which pushing the same image again does not repair (clients skip a manifest that exists). So the prune deletes by digest, repository by repository,
  every revision the repository's own tags do not reach (a tag's manifest, keep- tags included, and an index's children, read through the registry's API, after `protect-live-images` has written the keep tags; the revisions come from one `find` in the pod), and then
  runs the collection without the flag: every revision left is marked at its own repository's visit, so its links stay, in any order of repositories. A manifest a tag names that the registry cannot read stops the step before any delete, a registry that may not delete
  (`storage.delete.enabled` off, asked with a delete of a digest no repository has) stops it with that said, each delete is bounded and renews the lock first, a revision already gone answers 404 and is skipped, and a step that stops halfway leaves a state the
  flagless collection can run over (the next prune does the rest). **This protects only once every engine that collects is this one**: an older engine's `--delete-untagged` can still make such a revision of one a later release leaves untagged.
- Registry garbage collection runs while the registry serves (it is not put in read-only mode), so it is serialized with
  releases by leases: a release takes a coordination.k8s.io Lease in the registry's namespace before its push, renews it before every batch of the node's build and before every retry of one, before each archive of a local or tenant's push and before the database base copy, once as a bake ends, after the push and after each long phase, and holds it to its end. A renewal reads the Lease first and writes it only while it is still the release's and its hold has not ended (nor is within 30 s of its end): a lost, taken or expired Lease is refused and the release stops before the next build, and never writes it again; an API error is tried three times. A batch is limited to 55 minutes, so that it ends inside the hour with the renewal's worst case and that margin to spare,
  and the collector takes the Lease `registry-gc-lock` (a stale one is replaced against its resourceVersion, and only its own holder deletes it), then looks for other fresh leases and collects only when there are
  none (a release takes its lease and then looks for the lock, so one of them always sees the other; a release waits out a
  collection for up to 4800 s, then fails; each prune phase prints one line, with its counts and seconds, only when the phase ends, and a single command that outlasts the hold stops the prune with its step named). A lease older than an hour is a dead release's; the lock, renewed by its collector between the steps of a prune (after each cluster read, each live image and each check of the registry before the collection, whenever a renewal period of 60 s has gone by, and before each keep tag delete), each renewal still checking that the collector holds it, is a dead collector's after 10 min without a renewal, so a collector killed mid-prune blocks releases for minutes, not an hour. A push outside the engine (no
  lease) is still seen only as an open upload. The registry is restarted after each collection, so its in-memory blob
  descriptor cache never vouches for a collected layer. A release also asks the registry for each pushed manifest right after
  the push, with its config and every layer (index children too), each asked for its first byte, where a layer that answers 206 with no body (curl exit 18, as distribution up to 3.1.2 does for a layer its cache lists and the collector deleted) counts as lost (PRONTO-1868: a collection by something
  else, such as an older fork's release, leaves the cache stale and a reproducible push writes only links). A 404 restarts the registry once,
  under the collector's lock, only while it caches blob descriptors, no other release holds a lease and no upload is open, and bakes again; a second miss, a
  restart that may not run, or any other answer (a 5xx, a cut-off body, a timeout) fails the release before any rollout.
  The engine does not own the registry's Deployment (it only reads its env), so it cannot set `REGISTRY_STORAGE_CACHE_BLOBDESCRIPTOR`.
- A release whose registry maintenance fails is live: the failure is recorded in `pronto-release` (`pruned`, `prune_error`),
  and the command ends with status 3 once its tunnel is closed (from a `--check --build` that status means nothing was released and its registry lease was left behind). A prune stops before any deletion when a registry answers
  anything but 200 or 404 for an image the cluster names.
  What follows the prune is bookkeeping of that maintenance, never of the release: the collector's lock freed after a failed prune (except one the prune kept on purpose, because its work may still run: that one expires), the
  release's registry lease deleted and the outcome recorded. It runs once the release's own record is written, over an API that answers
  (one request is asked through the release's tunnel first; if it does not answer, even with ssh alive, one new tunnel is opened, and a
  second silence ends the bookkeeping). A step that fails is told in the status 3 message and in `prune_error` when that write lands;
  none fails a release that is live. A lock or lease left behind only expires (a lock's hold is 600 s, a lease's 3600 s, and neither is
  read as held once past it).

### Backups (`restore.nu`)

`#Backups` emits the ObjectStore `<app>-backup`, the Cluster's plugin and the ScheduledBackup `<app>-nightly`
(production only, so a preview never archives into production's path). The store is Contabo's S3 by default, or Google Cloud Storage with `google`, in steps that never change the store and the pods in one release
(a running primary with the new store and no token volume cannot upload, and its old primary then never rejoins): `google: {}` reads a stored key
(the Secret `<app>-backup-gcs`, key `credentials.json`) and changes the ObjectStore alone, so the Cluster and its pods render as they did;
`google: {token: {project, provider, serviceAccount}}` keeps that store and adds to the Cluster a projected token volume, its credential file
(a ConfigMap) and `GOOGLE_CLOUD_PROJECT`, which replaces its pods while the key still works; then `keyless: true` (it needs the token) switches the
store to the token alone, drops the Secret, and leaves the Cluster as the step before rendered it. release-cron ships every merged pull request together, so the release refuses `keyless` while the live Cluster archives through the plugin without the token volume, or while a running database pod lacks it (a database with no live Cluster may start keyless); still, confirm the token step has rolled every pod before merging `keyless`. A Google store keeps 21 days, S3's 30. In every
store base backups and WAL are gzip and the plugin checks retention every 6 hours once `backups.gzip` is set (PRONTO-1982; off, the ObjectStore has no compression and no sidecar block): no other field changes either. Turning `gzip` off again writes no new object compressed. `nu node/restore.nu drill` takes a base
backup now, counts every table's rows and reads the WAL position at the same instant (no lock: it needs a moment when nothing is in flight and the position has not moved, and says the database was too busy when it finds none), restores that backup into the namespace `restore-drill` up to, not including, that position (a recovery target `targetLSN` with `exclusive: true`; `drill --target-lsn` does the same for a named backup, below) once the WAL holding it is archived, and compares the databases of the cluster and every table of each exactly (each named `<database>/<schema.table>`; the counts of all databases are accepted only when all were read at one position), in both directions: an empty table that did not come back, a table that only came back, or any other count fails; `restore --to
<namespace> [--target-time <ts>] [--server-name <name>]` makes a recovery Cluster for a real incident, refused when its Cluster, first Backup or any object it would make is already in the namespace (a second restore never writes over a first): it reads the store's old folder and archives under a new `serverName` in the same store (default `<restored cluster>-<UTC time>`), with the plugin, the source's token volume and `GOOGLE_CLOUD_PROJECT` (a keyless Google store), the source's sign-in settings (superuser access and Secret, application database, owner and Secret, parameters), its managed roles and the Secrets they name, and takes a base backup once ready. The store and the folder it reads are the Cluster's plugin's (`barmanObjectName`, `serverName`), so a restored database can be drilled; when the plugin names no store, `<cluster>-backup` or `<cluster without -db>-backup`, whichever exists. A verb refuses the other's options. A restore that fails before its Cluster exists deletes what it had made only after a definite refusal of the Cluster (`Invalid`, `Forbidden`, `BadRequest`, `AlreadyExists`) and only what this run made; when the Cluster exists, cannot be read, or its create has an unknown outcome, it keeps the objects, the error names them, and a retry is refused until they are removed. Once the Cluster exists, a failure prints the steps that remain, one per line to stderr (lake drop, first base backup: wait for a running one, delete a failed one by name and make it again, then the drill); after a run through the tunnel they start with reopening the tunnel and its context, since the kubeconfig it used is deleted. The store is the plugin's, or the one default name that exists (both existing: say `--store`). It is named `<app>-restore`, the app being the source Cluster without `-db`.
A database that is no app is named instead of found: `--namespace <ns> --cluster <name> [--store <name>]` runs against the current kubeconfig. `drill --backup-id <id> --target-lsn <lsn> --counts <file>` writes nothing to the live database: it restores that backup to that position and compares the counts saved there (`{lsn, databases: [name], skipped: [name], tables: [{table, rows}]}`, all three required: `databases` because one with no table counts for nothing, `skipped` the ones that refuse connections, `datallowconn = false`, which are said as not compared and whose loss is a difference all the same). A drill's scratch Cluster keeps the application database and its owner but none of production's logins (no owner Secret, no superuser access, no managed roles), and never copies one. A drill reads a keyless Google store as the login `backup-restore` (read only); a store with a stored key has the database's own key copied into `restore-drill` until the token volume replaces it. A restore signs in as the database's own login, which is why it can archive.
`drill --server <name>` (an app's own drill only: `--from-server` and `--namespace` do not go with it) restores the app's newest backup onto another server, the one the app's release.cue gives for the tag `server=<name>`, and compares every table of every database there as any drill does, a difference failing it. The database, its store and its Secrets are read from the app's own server; the namespace `restore-drill`, the store, the credential file and the scratch database are made on the named one, through its own tunnel, and the scratch namespace is deleted there whatever happened (a deletion that fails is said). Nothing is written on the app's own server but the base backup and the closed WAL file, which every drill writes. A namespace `restore-drill` already on the named server refuses the drill before any write. Without `--server`, or naming the app's own server, the drill is as before. On another server a store at Google is read as `backup-restore` with the provider, the audience and the credential file of the app's render for that server (`Node.backups.google.token`; `restore.nu`'s `node-google`), never the live database's, which name the app's own server's pool: the scratch store then names no key and no Secret is copied, whether the live database signs in with a stored key or with none; a render with no such token refuses the drill before it writes.
What the named server must have first, since the drill does not install it: the CloudNativePG operator, the barman plugin with its certificate manager (the drill refuses before any write, looking at the named server and not the app's own, when the Cluster or ObjectStore kind is missing, or when the storage class the source names has no StorageClass object there: a storage class that is only a name is refused), network access from its pods to the store and, for a store at Google, to Google. The database image of a released app is `<server's own registry>/<app>-database-base:<major>@<digest>`, an address each server has for its own registry, so the drill (and `restore --server`) copies it from the source's registry to the target's through the tunnels' registry forwards when the target does not hold that digest: by digest, always to a tag of its own, `drill-<first 12 hex of the digest>`, so a tag the target already has is never read or moved, then read back; the command is refused before any database, namespace or backup is written when the copy fails or its digest cannot be confirmed (the target's registry may then hold part of the image). The image is named on the target by that server's own registry host (`build.registry.host` of its render). **The copied image and its `drill-` tag stay in the target's registry, and the registry's prune does not remove them.** Without crane a drill refuses and a restore goes on with a warning, since it cannot ask the registry whether a copy is needed. An image from anywhere else is left to the server to pull. A scratch Cluster that is not ready in an hour ends with its phase, the pods' waiting reasons and the recovery job's last lines, before the namespace is deleted. The pass line names the server it was tested on (its `api.ssh` and context); a `--server` that resolves to the app's own server says that no other server was tested. A store at Google (keyless or with a stored key) whose render for the named server gives the same provider as the app's own server's render, or, for a keyless store with a token volume, the live credential file's own provider, is refused before any write: that server's token would be refused there. The evidence of a scratch that is not ready is read with a 15-second limit on each read, as is the deletion of the namespace, and also lists the pods' conditions (an unschedulable pod).
`restore --follow --server-name <folder> [--name <cluster>] [--server <name>]` makes a copy that keeps applying the archive it was restored from: a replica Cluster (`replica.enabled`, `source` the folder it was restored from) with the same database, owner, Secret, superuser settings and managed roles as any restore, `smartShutdownTimeout: 0` (one copy, so a promotion's restart does not wait), and an archive of its own in `--server-name`, which is refused when it is the folder it follows; it takes no target time, and is refused for an app that runs events (the restored lake cannot be dropped on a read-only copy). The network policies of the source's namespace that select the source Cluster by its `cnpg.io/cluster` label are made again for the new Cluster, under names with the new Cluster's name. `--name` names the Cluster (default `<app>-restore`). `--server <name>` makes everything on the server the app's release.cue gives for the tag `server=<name>` (through its own tunnel), where the namespace may be the source's own; what the restore reads (the Cluster, the store, the Secrets, the policies) is read from the app's own server, or from `--from-server <name>` (its own tunnel), so a copy can be made on one server from a database on another. A copy that follows may sit beside a database of the same app: a Secret, store, credential file or policy already in the target namespace is used, and said so, when its content equals what would be written there (a Secret compared by its data, never printed; a store by the fields the restore names), is never counted as made, so a failed run does not delete it, and refuses the restore when it differs; the Cluster and its first Backup are always refused. A restore without `--follow` refuses anything already there. The namespace of the source is refused only when both sides are the same server, judged by where their APIs are, not by the text of the tag. A copy that follows reads and writes through stores of its own names (`<name>-backup`, copied from the source's store, which another server may hold under the same name for another folder; `<name>-archive` when `--archive-path <destinationPath>` gives the copy a path of its own to write). `--archive-path` is a destination path of its own (a folder beside the one it follows in the same bucket, or a bucket of its own), and `--server-name` is the folder inside it. The store keeps the sign-in of the one it was copied from, so where each path is a bucket with a sign-in of its own, the copy's login must be able to read the followed path and write its own: the restore cannot arrange that, it is made in the cloud's own configuration; the network policies it copies, only for a copy that follows, are those that select the source Cluster, whole, and those of other pods (the services') that name it as a peer, only the rules that do and only their directions, and only when the target already holds that policy under its own name, so the copy adds the way to the new Cluster and isolates nothing that was free (a policy that names this Cluster by `matchExpressions` is refused). `--archive-path` must be on the same kind of storage (scheme) as the store it is copied from. Both kubeconfigs are made from the caller's own before either is used. On another server the credential file takes the provider, and the token the Cluster asks Kubernetes for the audience, of the app's render for that server (`backups.google.token`), whatever the target's namespace holds; a render with none, or one that gives the source's provider, refuses before the first write. A policy of other pods counts as held by the target only when it has the same name, selects the same pods and governs at least the directions being copied (only the directions the source policy governs, and a rule of which names the Cluster, are copied); one of that name that differs is skipped and named in a line the restore prints. Only the projected token the credential file reads gets the audience, and a Cluster with none at that path is refused. Two policies that would be made under one name are refused. Every kubectl line of the steps printed after a failure names the context of the server the Cluster was made on (`--context`), and step 0 says which. A folder name must match `^[A-Za-z0-9][A-Za-z0-9._-]*$`, a Cluster name a DNS label. Without these options a restore and a drill are as before.
A drill interrupted by SIGTERM (or killed) leaves its namespace `restore-drill`, which holds the restored data and a copy of the store's credentials Secret (a keyless Google store has none): delete it by hand with `kubectl delete namespace restore-drill`. Until then the next drill refuses to start. Unlogged tables are not compared (their rows are never in the WAL), and equal row counts do not prove equal contents.
The lake's Parquet files are on the writer's volume, which no backup holds, while its catalog (the database `lake`) is in the database. So for an app that runs
events a restore is refused unless given `--drop-lake`: it waits for the recovery Cluster and drops the restored `lake` database, which the next release makes
again, empty. A restore is also refused when the Cluster still manages the role `lake` (a first release that failed leaves the database in the backups with no Deployment). `--drop-lake` touches the database only: the old Parquet
files stay on the volume `<app>-lake`. Once the app runs on the recovered database and the new `lake` is made, clear them by hand (`kubectl exec deploy/<app>-lake -- sh -c 'rm -rf /lake/data/*'`, with the writer idle) so a fresh catalog does not sit beside orphan files.

#### Two engine steps the server-side apply needs

- **A Recreate Deployment with an older `rollingUpdate`.** A field another manager wrote (an older client-side apply's `rollingUpdate`) stays
  through a forced server-side apply, and the apiserver refuses `rollingUpdate` beside `type: Recreate`. Before the objects are applied, each
  rendered `Recreate` Deployment whose node object still carries one gets one JSON patch, `replace /spec/strategy` with `{type: Recreate}`; its
  pod template is untouched, so nothing rolls. Under `--check` the patch is a server dry run, and that Deployment is asked as the patch
  alone. A Deployment that names no namespace, with none given, is refused.
- **The database's image and parameters together.** CloudNativePG's webhook refuses a change of `imageName` and of the configuration in
  one request while `primaryUpdateMethod` is `switchover`. When the node's Cluster runs another image and a rendered
  `postgresql.parameters` value differs from the node's (only the render's keys: CloudNativePG fills its defaults into the node's list),
  the Cluster is applied twice: first the render with the node's image, with the other objects; then, once it settles, the render whole,
  the image alone. Settled is, on two reads in a row: phase `Cluster in healthy state`, `readyInstances` equal to `instances`, and every
  instance reporting `pendingRestart: false` and a `loadedConfigurationHash` it did not have before the first apply (each instance's own
  status, read through the API server's pod proxy as `kubectl cnpg status` does; an instance under a new name is on the new
  configuration). The hashes are read before the first write: a status that cannot be read, or one with no hash, stops the release with
  nothing written. The wait is bounded by `waits.primary + waits.standbys` (600 s by default), polled every 3 s; its error names what it
  still waits on, and says the new parameters are applied and stay and the image was not changed. Where the render also changes `stopDelay` and the app names `database.stopElectric`, settled also means every instance pod is not terminating and has a `terminationGracePeriodSeconds` equal to the Cluster's effective `stopDelay` (CloudNativePG recreates the pod for it, after the reload); an app without `stopElectric` does not wait for that. Under `--check` the first apply is the
  server dry run and the second is printed as planned. A tenant's publisher needs `get pods/proxy` in its namespace for the wait: a
  two-step release of a publisher without it is refused (in a check too), and the provisioner's Role is not widened for it, since
  `pods/proxy` would also reach each pod's Dapr API.

### A tenant's release

`release.nu --tenant <namespace> --host <host> [--push-kubeconfig <file>] [--check [--build]]` releases an app that is not the operator's
(a game Studio publishes) into a namespace its provisioner made, at the one address the namespace was given (PRONTO-740 S2). It has two actors
and no tunnel: the **publisher**, the `KUBECONFIG` it is given (a ServiceAccount with rights in the namespace alone), and the **push
identity** (`--push-kubeconfig`, or with none the pod's own account, which the environment must say is a pod), which alone may reach the
node's registry pod, the registry's lease and the Envoy Gateway data plane.

- **The tags.** The engine passes `-t tenant=<namespace> -t tenantHost=<host>` to every `cue export`; the app's `release.cue` declares them
  (`@tag(tenant)`, `@tag(tenantHost)`) and binds them into `Node.tenant.{namespace,host}` (and `hosts.production`), which the engine checks
  came out as named. Naming a namespace is what makes `Node.tenant` a publisher's (without one it is the operator's ceiling, `quota` and
  `limitRange`, as before): the namespace, host and origin are the tenant's, the images are `127.0.0.1:5000/<namespace>/<app>-<service>`
  (the image check holds each one to that path), `build.registry` is pinned, and `tenant.buildkit` can only be the tenants' sandboxed buildkitd
  (`tcp://buildkitd.pronto-buildkit-tenants.svc:1234`).
- **The build.** Untrusted Dockerfiles never reach the operator's buildkitd, which has no sandbox and could overwrite any image of the registry:
  the images are built on the tenants' buildkitd as OCI archives (`output=type=oci`, nothing pushed), and pushed with `crane push` by the push
  identity through a port-forward to the registry pod, then read back (`lost-images`). A lost image fails the release: a tenant's release cannot
  restart the registry. The registry's lease and the door check run as the push identity too.
- **What is written.** Only kinds in `#PublisherKinds`, the subset of `#Served` the publisher's Role grants (`#PublisherRole` makes the Role's rules from the same table, `#PublisherResources`: one table, so a kind added to it reaches the generated Role; Studio's own Role stays a separate list until it adopts `#PublisherRole`, so a live Role does not change with the table until then; what a publisher only reads and its Lease are stated beside it), all in the namespace: no Namespace and
  no NetworkPolicy of upstream's (the provisioner's own isolate it), no quota, LimitRange or egress policy (`tenant.quota` and friends are
  ignored), no backups, no CronJob, no database base image. A service with `jail`, `google`, `egress` or `clock`, a blob plane, a metrics
  export, a Gateway that is not 80/HTTP, an image outside the tenant's path and an origin that is not the host are refused (schema `violations`).
- **What the game's author cannot bypass.** The game's own `release.cue` defines `nodeManifests`, and `node/schema/node.cue` is a file of its
  repository, so the CUE refusals are only as good as what it loaded. In nushell the release therefore (before reading the game's CUE) requires the namespace
  to be `^studio-[a-z0-9-]{1,55}$` and the app's `node/schema/node.cue` to be the engine's own copy byte for byte (`#PublisherKinds` is read from
  the engine's copy, the one list), and (after the render, before anything is applied or asked of the server) checks every object again: a
  publisher's kind, in the tenant's namespace; a Service that is a ClusterIP with no `externalIPs`; in a pod, no `publisher`, `studio-builder`
  or `studio-provisioner` service account, no `hostUsers: false`, host namespace, `hostPath` or privilege, no `procMount` but `Default`, no
  Unconfined seccomp or AppArmor profile, and every container's and initContainer's image under `127.0.0.1:5000/<namespace>/`. The
  tenants' buildkitd and the registry are pinned again there. Every issuer its auth names (a `*_ISSUER` or `*_INTERNAL` setting of the auth provider environment or the compose auth service) must be exactly
  one of `#TenantIssuers` in the engine's schema (`https://id.bonkchess.com`, Studio's sign-in broker), an https name with no credentials, port or
  IP address: the release registers its clients at the issuer from Studio's builder pod, so one the game chose would be a request the pod makes
  for it. Refused, naming the key, before anything is built or any issuer is fetched. `build.include` names only files under the app's real folder (no absolute
  path, `..` or link out of it), and a tenant stages regular files only.
- **What is skipped.** The operators' versions, CRDs and nodes, the namespace's label, the prune and the collection, the registry restart, the
  tunnel and every `exec`. `--preview`, `--delete`, `--schema-from`, `--adopt`, `--serving`, `--verified`, `--prune` and `--access` are refused with `--tenant`,
  as are a SOPS file (the cluster's key is the operator's), `hooks.afterJobs`, `hooks.beforeJobs`, `quiesce` and `TRUSTED_JWKS`.
- **The namespace.** A publisher cannot read a namespace, so it is asked what it may do instead: it must be able to create Deployments in it and
  must not be able to create namespaces (an operator's kubeconfig is refused); the ConfigMap `pronto-release` must be absent or say this app
  (`data.app`, which only a tenant's release writes): one app per tenant namespace.
- **The door check** reaches the Envoy Gateway data plane as the push identity. In the builder pod (no `--push-kubeconfig`) it dials the
  Service's ClusterIP, so no right to forward into the gateway's namespace is needed; with a kubeconfig (off the cluster) it forwards to it.
- **Compose is checked before it is resolved.** `docker compose config` reads env_file, secrets' and configs' files and extends files with the release
  process's own rights, so `tenant.nu check-compose-sources` reads the compose files (and `.env`) first and refuses an `include`, ssh forwarding, a
  `COMPOSE_` variable, and any path that is a variable, a URL or outside the app's folder (as it resolves after links). The staged copy is what bake may
  read, so the project's paths inside the app's folder are rebased onto it (`push.nu rebase-paths`) before the build. An ExternalSecret whose target
  template is a service account token, or any Secret or ExternalSecret naming a service account in a `kubernetes.io/service-account.*` annotation, is refused.
  A dry run with no build holds no lease and asks for no push identity.
- **Rights to add on the node, before Studio publishes through it:** the push identity (`studio-builder`, `studio-rc-builder`) needs `leases`
  (coordination.k8s.io: get, list, create, update, patch, delete) and pods/portforward in `pronto-registry`, and get/list on `services` in
  `envoy-gateway-system` (`services/buildkit-tenants/metal.nu` in bsoneca/pronto; with a kubeconfig also pods/portforward there). The preflight names the Role it misses.

### Quiesce and `hooks.beforeJobs` (PRONTO-740 S4c)

For a release whose schema Jobs must not meet live writers (Bonk Chess's flip onto upstream's timers), the Node names the Deployments to hold at 0:

```cue
quiesce: {
	deployments: ["brawl-chess-crud", "brawl-chess-ticker"]   // each must be a Deployment of the render, never Electric or the metrics export
	when:        ["nu", "node/hooks/timers.nu", "when"]        // required with deployments
	seconds:     90                                            // the default: how long their pods may take to go
}
hooks: beforeJobs: [["nu", "node/hooks/timers.nu", "adopt"]]
```

Before the release's first write (never under `--check`), right after a leftover quiesce is put back, the engine runs `quiesce.when` in the app's folder, which prints exactly one word; `busy` or a bad word therefore stops it with nothing applied and no Deployment quiesced (a clock held for a handover may already have been scaled to 0 or its CronJob resumed, which only leaves the earlier clock), and `skip` goes on without scaling. Between `copy-schema` and the Jobs, on `quiesce`, the engine scales each named
Deployment that exists to 0, writing its replica count in the annotation `pronto.dev/quiesced-replicas` in the same patch, and waits until no pod of its selector is left
(`seconds` for all, then the release fails). `skip` scales nothing. `busy`, any other word, or a failed command fails the release with no Deployment quiesced (a clock's hold, above, comes first). Then
`hooks.beforeJobs` run (also on `skip`), like `hooks.afterJobs` and with the same environment.

Every failure path puts the recorded replicas back and drops the annotation (one patch each), before `rollout undo`: a failed `when`, scale, wait, hook,
Job, rollout or later step. `kubectl rollout undo` restores a pod template, never `spec.replicas`, which is why the engine owns this. A release that died
while quiesced (a lost tunnel, a killed process) is put back by the next release of an app with `quiesce.deployments`, before it reads or writes anything else, or by
`nu node/release.nu --unquiesce [--app <dir>] [--preview <name>]`, which does only that and goes with no other flag. Step 12 applies the Deployments at the render's replicas, drops the
annotation once their rollouts pass, and prints `quiesced <names> for <s> s`. A tenant's release refuses `quiesce` and `hooks.beforeJobs`, as it does `hooks.afterJobs`.
With the empty defaults none of this runs: no extra read or write. For the same reason the preflight restore does not run for an app that has dropped `quiesce.deployments`: a stale annotation left by a release that died before the app dropped it needs `--unquiesce`.

### A preview's secrets (PRONTO-2271)

A release applies `Node.secrets` (default `secrets.metal.enc.yaml`). A preview reads only `secrets.<preview>.enc.yaml` in the app's folder, and none when it is absent
(the services' Secrets must then be in the namespace). It refuses a set `Node.secrets`, the preview name `metal`, a preview whose own file is the one production reads (`Node.secrets`, or its default, also through a link), and a file that is a link, before `sops` runs.
One age key decrypts every file: this guards against accidents, not against a hostile committer.

### Tests

```
./saytw --script tools.nu cue vet -c ./node/engine/tests
for t in schema release restore contract; do ./saytw --script tools.nu nu node/engine/${t}_test.nu; done
```

The CUE cases need `cue` alone. `schema_test.nu` also runs `admission_test.nu` (PRONTO-2126), so it needs `curl`, `tar` and, on a cold cache (`~/.cache/pronto-offline-admission`, or `XDG_CACHE_HOME`), the network. The release, restore and tunnel tests run against fakes of
kubectl, sops, ssh, nc, curl, docker (compose and buildx) and crane (`fixtures/fake-kubectl`); they and the contract test render the fixture
app (`fixtures/aprende`, a copy of what an app's release.cue holds; `fixtures/studio` and `fixtures/brawl-chess` are the shapes of those apps) with upstream's real schema, so they need
the CUE registry, and a pronto runtime (`PRONTO_RUNTIME`, or mise's tool the module under test names, 1.21.0 for v1.21.1 and 1.28.2 for v1.28.3, which ci overrides with PRONTO_RUNTIME; its upstream release_test.nu also needs `cue` and `nu` on the PATH) whose seven
helpers run for real (register-clients, which runs deno and writes to an issuer, is faked there and never called by a `--check`). The contract test, per upstream pin (`pronto_pin`), holds that the engine's release
data, its objects and its kubectl order equal upstream `main -e gke`'s, except the engine's declared patches
and extra steps; a new pin is validated by adding it to `validated_pins` and fixing the engine before an app moves its own. `CONTRACT_PIN` picks the module under test (default: the newest pin).
ci runs it on 1.37.1 only, so a newer pin is run by hand before it is added; `CONTRACT_PIN` also runs it by hand on each older shape of upstream's release: runtime 1.21.1's (the providers' names `auth-provider-environment` takes) and 1.28's (the deployment of `config.json`, named by `PRONTO_DEPLOYMENT`, or the only one on k8s;
the release data then carries `auth.deployment`), and a third from 1.29 (module v1.31.2 on runtime 1.31.1: k8s/ is v1.29.0's from 1.29.0 to 1.31.2, and module v1.32.1 on runtime 1.32.0 holds the same shape with upstream's 1.32 changes, which the engine needed nothing for; its release is told the deployment's name, `--name`, which the contract test passes and the engine takes from `Node.name`, and the data carries `App.name`). From 1.34 (module v1.34.1 on runtime 1.34.0; 1.33.x was not checked) upstream's release replaces the migrate service's `PRONTO_DEPLOYMENT`, which compose gives an app that declares flags as `dev`, with the deployment it runs as; the engine does the same for every pin (`render.nu`'s `release-data`, refusing the release where no deployment can be determined, never leaving `dev`), and the contract test's `flagged` fixture holds it. From 1.36 (module v1.36.1 on runtime 1.36.0; module v1.36.0 names 1.35.0 and 1.35.x was not checked) upstream doubles every `$` of the initdb Job's script itself (`#Verbatim`), which the engine's `#TuneInitdb` reads as already doubled, tunes and doubles once; the contract test compares both doubled. Upstream's `runtime-services` also takes the facts and leaves out `hostOnlyServices` (and services scaled to 0), which the engine passes from 1.36 (`runtime.nu`'s `has-host-only-services`). Both older shapes are held by release_test.nu too (`PRONTO_RUNTIME_1_28`).

**The namespace patch (1.29 on).** `#ReleaseSpec.namespace` is always `name`, so the App can no longer say the release's namespace: a preview's (`<app>-rc`) or a Studio tenant's. The engine renders upstream's objects in the App's namespace and moves them to `Node.namespace` (node.cue's `#Manifests`, `rehome`): every object in the App's namespace and the Namespace named after it, never an object's name (the rc keeps the Secrets and a tenant its databases). It applies only where `App.namespace == App.name`; an App that still says `namespace: Node.namespace` (upstream before 1.29, a preview or tenant release.cue written for it) is not touched, and an object in any other namespace stays there and is refused (`is in namespace ..., not ...`). Inside the specs, `.<ns>.svc` addresses and `kubernetes.io/metadata.name` label values naming the App's namespace are rewritten to the release's, and an object that still names the App's namespace in another form (a `namespace` field, a `namespaces` list, an `In` matchExpressions on the label, a short `<x>.<ns>` address) is refused, so an rc or a tenant is never pointed at production's. `refuse` (release.nu) accepts both. The engine never calls upstream's `named-as`: the node rule sets no `PRONTO_DEPLOYMENT`, and `.pronto/cluster.json`'s `deploymentNames` (the fixtures carry them, for the contract test's run of upstream) are only read by upstream's. The contract test undoes the move as a declared patch in the preview variant. On 1.28 the deployment's broker (`identity.broker`) is where the clients are registered, so it is held to a tenant's issuer list as an `IDENTITY_BROKER_ISSUER`; a dev-tier deployment is never inferred; and the broker of the deployment's section is the one registered even where `Node.auth.oidc` names an issuer (the service reads its broker from the configuration its image holds, which the engine cannot read, so the two must agree: generate writes both).

### The access report (PRONTO-4825)

`nu node/release.nu --access [--app <dir>] [--preview <name>]` compares the live database with one built from the app's files, prints what only one of them has, and changes nothing. Exit 0: the same; 5: they differ; any other: an error.
Run it in a clean checkout of the commit `--serving` prints (any other is refused), with the app's tools installed. The live side is one query of the primary, in a session that cannot write and gives up after 10 s behind a lock.
The stated side is a scratch database on this machine, built by the `database`, `migrate` and `auth` processes of `.bayt/process-compose.yaml` (auth makes its own schema when it starts), with the logins `Node.database.logins` names made as the operator makes them (in the roles their `inRoles` lists and in no other), and removed. It takes no slot of the machine's budget (`tests/slot.ts`), so run it inside a claim where others work.

A line is a schema's, table's, view's, sequence's, column's or function's grant, a server parameter's, or a default one; an owner, the database's too; a policy; row security; a function's arguments with their defaults, and body (as one digest), settings, whether it is strict and how volatile, and whose rights it runs with; a view's query (as a digest) and options; a trigger and whether it is on; a role's attributes, or its membership in another.
The files run once in the scratch database: access that only a replay of them gives, or takes, is reported. So is what an earlier version of the files, or an earlier host of the database, left behind: a role no file makes any more is a line until it is dropped.
The logins are made once the migrations are done, so what a migration grants a login only if it exists is never in the scratch database: it shows as only live.
Left out, so not found by it:

- three facts CloudNativePG makes in every database, and only as it makes them: `streaming_replica` logs in and replicates, `cnpg_metrics_exporter` logs in, and it is in `pg_monitor`. Anything more on either, and any other `cnpg_*` role or membership (a Pooler's), is a line
- a role's or a database's settings (`ALTER ROLE ... SET`, `ALTER DATABASE ... SET`), a role's connection limit, and passwords and their expiry
- a column's default, a dropped CHECK constraint, and a foreign key's triggers turned off
- grants on types, languages, databases, large objects, foreign data wrappers and foreign servers, and on the objects of `pg_catalog`
- rules, event triggers and publications
- what an extension owns
- the schemas `pgroll`, `_pronto_initdb` and `public_<migration>` (pgroll's versioned views)

`node/engine/access_test.nu` holds a case for each kind of line, on a real server (`PG_BIN`).

### The cluster's admission policies for tenant namespaces (PRONTO-1941)

`#TenantAdmission` (schema/node.cue) is what `tenant.nu check-objects` refuses, refused again by the API server for a publisher's token applied
directly: six ValidatingAdmissionPolicies (`<name>-pods`, `-templates`, `-objects`, `-services`, `-secrets`, `-clusters`) and their bindings, matching only namespaces
that carry `label`. Every rule is built from the definitions check-objects reads (`#TenantClusterSpec`, `#TenantParameters`, `#TenantRefusedRoles`,
`#TenantRefusedMetadata`, `#TenantVolumeTypes`, `#TenantForbiddenAccounts`, `#TenantDatabaseImages` ...), so the two cannot drift. The app gives its values:
`label`, `name`, `registry`, `operators` (the database operator's account), `controllers` (the kube-system controllers that make pods, named one by one) and
`actions`: `["Warn", "Audit"]` while the violations are read, then `["Deny", "Audit"]`. Apply them with the node:
`cue export ./node/schema -e '(#TenantAdmission & {label: "studio.bsoneca.com/tenant", name: "studio-tenant"}).objects'`.

`#GeneratedFrozen` (PRONTO-2624) is the one policy that is not the tenants': it freezes an ExternalSecret that draws from a generator (an UPDATE of its labels, annotations or spec is refused; DELETE, the status subresource and external-secrets' own account pass) in every namespace, since an app's own (`studio`, `aprende`, `brawl-chess`) holds them too. It is applied once per node, with the node, like `#TenantAdmission` ("Apply them with the node"), as `(#GeneratedFrozen & {name: "<node>"}).objects`, never from an app's cluster part: one policy covers every namespace, and a copy per app would collide on its name.

A Cluster policy reads what the API server stores, so it allows the fields the CRD defaults (`#TenantClusterDefaults`); the engine's own check sees the
rendered object before them. A request that changes nothing of a Cluster's `spec` is not judged again. Until `actions` has Deny, count the violations with the
apiserver's `apiserver_validating_admission_policy_check_total{enforcement_action="warn"}`: the node's k3s may write no audit log.
`node/engine/admission_test.nu` holds a test for each rule; with `--kind <context>` (a kind cluster with CloudNativePG's CRDs) it also asks the API server.
Without a cluster it also evaluates the CEL (PRONTO-2126): each rule alone, against each case of the API-server run, a case at each edge of each bound of `#TenantParameters` (the upper edge in each unit, the lower in the table's own unit) and a Cluster with its CRD's defaults and a pod as the server stores it, by `kyverno apply` of the Kyverno CLI v1.20.0, which runs a ValidatingAdmissionPolicy through the apiserver's validating-admission code (that of the Kubernetes it vendors, not necessarily the node's k3s). A case must be refused by the policy it names (and by the rule it names, when it names one) or admitted, every rule must judge each case that applies to it, and each rule must refuse one case and admit another, so it catches the mistakes its cases exercise: an extra parenthesis, a wrong field name or an inverted condition turns it red where a case reaches that branch, and a branch no case reaches is not judged. The CLI and the CloudNativePG and External Secrets CRDs are fetched by version and sha256 into `~/.cache/pronto-offline-admission` (`XDG_CACHE_HOME`); ci runs it from `schema_test.nu`. What it does not cover: every request is a CREATE with no old object and the CRD schema refuses nothing, so the frozen ExternalSecret, the legacy Cluster and the `crd:` cases stay with `--kind`; the objects are judged as written, except the two defaulted ones (the server fills in the CRDs' defaults, a pod's service account volume and a Deployment's template defaults first, and CloudNativePG's mutating webhook, which runs before the policies, adds more to a Cluster, such as parameters; the Cluster case has the CRD's defaults alone, so a default, injected or webhook field in no case of those two is not judged); the cost limits and matching are the CLI's vendored ones; and an ExternalSecret that only the engine refuses (`engineOnly` in `tests/externalsecret/cases.cue`: another release's `<app>-db-postgres`, which no policy can tell from the release's own) is admitted by the policies and refused by the engine's own check. Eight cases are `offlineOnly` (a pod made with `ephemeralContainers`, a service account token Secret without its annotation, a pod with a `runtimeClassName` that names none, a Cluster with `imageCatalogRef` beside `imageName`): the API server refuses them before any policy, so only the offline run holds them and `--kind` skips them. A green offline run is not the green `--kind` run on a cluster of the node's Kubernetes version that turning the policies to Deny needs (PRONTO-2108).

### An app's cluster part (PRONTO-734)

An app's own objects never include a cluster-scoped kind (`#ClusterScoped`). What its tenants need beyond the namespace (a Namespace of its own, ServiceAccounts, the
ClusterRoles and bindings of their rights, the admission policies of `#TenantAdmission`) is its **cluster part**, `Node.clusterPart` (`schema/node.cue` `#ClusterPart`): `objects`
of the kinds in `#ClusterPartKinds` only, each labelled `label` (the fixed value `pronto.dev/cluster-part: <app>`), applied under `manager`. A token Secret
(`kubernetes.io/service-account-token`, naming a ServiceAccount of the part in its namespace) holds no data of its own, a ClusterRoleBinding names a ClusterRole of the part, and no `kube-*` namespace is the part's. The label key (`pronto.dev/cluster-part`), its value (the app) and `manager` (`pronto-<app>`) are the app's, not the Node's choice, and `cluster.nu` checks them again. It is refused with `--preview` and for a tenant's release, and an app without one runs none of this.

`cluster.nu` applies it at step 4b of the live release, after the server's dry run of the render and before step 5, inside the namespace's Lease:
1. **Read and classify** every object, then every labelled object of the four retirable kinds. An object is *ours* (the label), *adopted* (no label, but an apply
   under `manager` made it: the first adoption, labelled by the apply) or *foreign* (anything else, another part's label included). A foreign object stops the
   release before any write, and so does a failed read.
2. **Apply**, server-side under `manager` and never forcing conflicts: policies; the wait for each policy's type check at its current generation (a
   warning fails, before any binding makes the policy enforce); the bindings; then the Namespace, ClusterRoles and ServiceAccounts, the token Secrets (created when absent, never written again; an adopted one is only labelled), and
   the ClusterRoleBindings. The probes (below) run between the bindings and the rights; PRONTO-737's staged swap (below) goes there too, after them.
   **Probes** (PRONTO-735, `#ClusterPart.probes`): a type-checked policy can still be unenforced by an API server whose watch has not yet seen its binding, so before any right is granted
   each probe (`name`, `as`, `object`, `expect: denied | admitted`, a `message` a denial must carry) is asked as `kubectl create --dry-run=server --as=<as>`, again every second while the
   verdict is the opposite, all under one 60 s deadline. A refusal is an admission policy's (`denied request`); any other error (a missing CRD, a refused impersonation, a name that exists) fails at once, never a skip. The
   expected verdict is the probe's, never read from a policy (a denied probe names its `message` or its `policy`, matched as `ValidatingAdmissionPolicy '<policy>'`; a 429, a timeout or a reset connection is retried inside the deadline). RBAC runs before admission, so a probe whose user the part's own rights first grant is refused as forbidden: it is asked again after the rights are written, in the same step and deadline, so \"before any right\" holds except for a first grant. A probe that fails leaves the bindings enforcing (stricter, never looser); the next release starts over. An app writes the probe's object from the same CUE facts as the policy it proves. `--check` asks none (a dry run enforces nothing).
   **Staged guards** (PRONTO-737, `#ClusterPart.staged: true`, off by default): applied in place, a changed policy enforces as soon as `kubectl apply` writes it, so a type-check warning or a failed
   apply leaves a mix of old and new rules. Staged, each policy and binding is renamed `<name>-<h10>` (h10: ten hex digits of the sha256 of its spec with keys sorted; a binding's is taken after
   its `policyName` is renamed, so a changed policy renames its binding; the app's name is kept in the annotation `pronto.dev/cluster-part-base`), so a changed rule is a new object beside the old one.
   Order: the new policies (unbound, inert) and their type check; the new bindings (old and new both enforce, the stricter); the probes (a denial by either generation meets them, so they prove only that the overlap enforces); then the swap in two halves, before the first right: the old bindings are deleted and the probes run again (own deadline), met only by the new policies' exact hashed names (a staged part's denied probes name their `policy`; a probe with no `policy` cannot tell the generations apart, and a part with no denied probe has nothing to check the new bindings with), so a rule that admits what the old one denied is caught; then the old policies are deleted. A failure after the new bindings went in (a failed apply, a probe, a delete) deletes the bindings this run created, and after the old bindings went, creates them again from what step 1 read (server-side applied under `manager`; their policies still exist), so the old guards alone enforce; if one cannot be put back, the new bindings are kept, never both removed. A binding changed over an unchanged policy shares its policy's name with its predecessor, which the probes cannot tell apart. A rerun after a run that died leaves that run's bindings bound beside the old set until its own swap. The guards an earlier hand applied
   under the app's own names (no label, under `manager`) are retired by the first staged release; the same names held for someone else stop it before any write. A probe's `policy` stays the app's name and is met by
   `<policy>` or `<policy>-<h10>`, since either generation may refuse during the overlap. A guard's name is at most 242 characters. A release that dies between the swap's two deletes leaves an unbound old policy, which the next one retires.
3. **Retire** what carries the label and left the spec: bindings, policies, ClusterRoleBindings, ClusterRoles, each `kubectl delete --raw` carrying the uid and
   resourceVersion that were read. Nothing without the label is deleted.

Removing the part from the Node leaves what it made: step 4b no longer runs, so its policies, bindings and rights stay until someone deletes them by hand (as do a Namespace, ServiceAccount or token Secret after an object leaves the spec; only the four retirable kinds are retired).

`release.nu --check` runs the same reads and refusals and turns every write into a server dry run. The part only moves forward, like a migration: `rollback.nu` restores
Deployments, not the part. `cluster_test.nu` holds it against `fixtures/fake-kubectl-cluster`.

### A tenant's build on the shared buildkitd (PRONTO-1945)

The tenants' buildkitd (`pronto-buildkit-tenants`) is shared, and its cache mounts (`RUN --mount=type=cache`) are shared by id across builds: the id is the Dockerfile's choice, the target
path by default, so one tenant could seed what another's build runs. `push.nu tenant-images` therefore gives every build `BUILDKIT_CACHE_MOUNT_NS=<namespace>` through bake's `--set` (buildkit's own prefix of every cache mount id, those an ONBUILD trigger brings too; a tenant's own `args` naming it are refused), and makes the staged copy safe as defence in depth, never the author's files: `tenant check-build-keys` refuses
the compose keys that reach past the context or pick where a cache comes from (`cache_from`, `cache_to`, `ssh`, `secrets`, `network`, `extra_hosts`, `entitlements`, an inline Dockerfile), a
`BUILDKIT_SYNTAX` argument, and a docker-image additional context a tag can move; `tenant stage-dockerfile` makes each cache mount's id `<namespace>/<its id, or its target with / as _>` (a flag, key and type in any case) and refuses a
`# syntax=` directive (the official docker/dockerfile one is dropped, a BOM with it; `//syntax=` and a JSON Dockerfile are refused too), an `escape=` directive, an escape character in a mount flag, an id with `..` or `/`, an `x-*` extension key under a service or its build, (a build frontend of the Dockerfile's own, which can issue any cache id), a mount flag that names a variable or is quoted, and a `--mount` with no `=`. A git remote
(`git@...`, `github.com/...`) is no path: refused as a build context, as `https://` and `git://` already were. Bind, secret and ssh mounts are not rewritten: a secret or ssh mount needs a compose `secrets` or `ssh` the build keys refuse, and a bind mount reads the build context or another stage only. The staging words are reserved (a Dockerfile with `__TENANT_` is refused), and a heredoc is read only in a RUN, COPY or ADD of one line: one with a continuation line and `<<` anywhere in it, is refused, and so is any word with `<<` that is not `<<NAME`, `<<-NAME`, `<<'NAME'` or `<<"NAME"` (NAME: letters, digits, underscores; an `N` file descriptor may lead), and any `<<` in an ONBUILD, and any control character but tab, line feed and carriage return, and any carriage return that does not end a CRLF line end, and any non-ASCII white space (a continuation is a backslash, spaces and tabs, and the line end), since buildkit joins the lines with no separator and reads the joined words (a hand split of them kept diverging from its parser). A file descriptor before `<<` (`3<<EOF`) is a heredoc, as it is there. The layer cache stays shared (content-addressed: no tenant can place a layer another's
build reuses); one buildkitd per tenant would isolate it too, at a pod's cost per owner, and is not done.

## The node host

What any pronto node's host needs, whatever it runs (`node/host/`): this node is a lab for hundreds of apps per VPS,
so a bound every node needs is written here once, with defaults, and each repository keeps only its own values.

- `schema/host.cue`: `#Host`, with `dockerGC` (the Docker cleanup's age, tag pattern, build-cache and total caps, schedule) `imageCron` (cron files the node's image ships that this node retires; none by default) and, opt-in, `kubelet`, `daprHeal`, `diskWatch`, `critical`, `registries` and `dapr`.
  A repository unifies `#Host` with its values; CUE refuses a cap at or under the cache, an age under one hour, a pattern with a quote.
- `host.nu apply` (PRONTO-2102): the installed files and folders belong to root, and root's group as the machine names it (`root` on a Linux node, `wheel` on a Mac), whoever runs it: a file or folder owned by anyone else is drift under `--check`, with `--node` (through sudo) and without it. Without `--node` and `--root` it changes this machine's own `/etc` and `/usr/local`, so it must run as root (`sudo`), `--check` too: run as anyone else it refuses at once, before it reads or changes a path. `--root <dir>` (a staging folder, as the tests use) puts every path under the folder and compares the user who runs it alone, group aside.
- `docker-gc.sh`: a static script. Each release@k8s bakes its images with the node's dockerd, tags them `localhost:<port>/...` and
  pushes them to the node's registry; nothing removed them until Docker held 200G and the node went down. The timer's job removes tags
  last tagged over `minAgeHours` ago (by reference, never forced, so an image a container uses stays; a tag time it cannot read keeps the image),
  dangling images, and build cache past `buildCacheGB`, and fails when Docker still holds more than `capGB`. `--dry-run` only lists.
  It reads its settings from `/etc/pronto/docker-gc.env`.
- `dapr-heal.sh` (PRONTO-2191): a static script on its own timer (`pronto-dapr-heal.timer`, every five minutes). A pod that asks for a
  Dapr sidecar (`dapr.io/enabled=true`) and runs no `daprd` container was admitted while the injector was down (the 2026-11-27 disk outage:
  aprende's flagd, whose Dapr port then refused every call and answered every OFREP evaluation 500) and never gets one by itself. The job
  lists such pods in the operator's `namespaces` only (required, no default: a node says its own; the schema refuses dapr-system, the system namespaces and Studio's `studio-<owner>-<app>-<hash>` tenants, so a tenant can neither trigger a roll nor turn the check red), not deleting, not finished, older than `graceSeconds`, with no `daprd` among the containers or the init containers (a native sidecar), and once `dapr-system/dapr-sidecar-injector` has a ready replica rolls
  each one's owner (`kubectl rollout restart` of the Deployment its ReplicaSet belongs to, a StatefulSet or a DaemonSet, each taken from the owner reference marked `controller`, then checked against the live workload: its uid is the reference's and its pod template asks for the sidecar; the mark is written before the restart is asked for, and a restart is a patch of the workload's pod template with an attempt id (`pronto.dev/dapr-heal-attempt`), the id and the uids of the bare pods it covers written into the mark first; on a later sweep the id on the workload is compared with the mark's, and if it is not there (a reboot, a lost request) the same patch is sent again, whatever the cooldown; no clock or error text is read. The patch answers with the workload, and the mark then holds the digest of its pod template (keys sorted, the attempt annotation left out) and its generation (the attempt acknowledged; one that landed but was never acknowledged is acknowledged by the next sweep at the template it has, and a rollback that takes the annotation off an acknowledged attempt is not sent again) and the workload's uid (a workload deleted and made again under the same name does not read its predecessor's mark: it is dropped). The digest needs `jq` and `cksum` on the node: every sweep checks that both run before it reads a pod, and fails without them; where a workload's digest cannot be computed nothing is rolled and the run fails. A template has changed since (a release, a rollback to another template, a manual `kubectl rollout restart`, another rollout) only when the digest and the generation both moved: a scale or an HPA moves the generation alone, and a default field a Kubernetes upgrade adds moves the digest alone. A change makes its bare pods a new incident that gets an attempt once the cooldown is out, whatever their age; on an unchanged template a pod the attempt covered or made inside its cooldown, still bare past it, is an error, never a second roll. A mark of the version before (a generation, no digest or uid) is adopted at the workload's template and uid, with its time and attempt count kept: the adoption restarts nothing, and the workload is judged afterwards as before (a bare pod the mark does not cover gets the one more roll its count allows; a template changed before the upgrade cannot be seen). A mark is removed only once its workload is confirmed rolled out as `kubectl rollout status` reads it (observed generation current; ready, available, updated and counted replicas as wanted, so no old pod is left; a RollingUpdate StatefulSet's current revision its update revision: an OnDelete one's never moves, and a partitioned one's never reaches it, so a partitioned rollout never counts as finished; a StatefulSet's availability is not read) or gone, never because a sweep saw no bare pod of it (a Recreate rollout has none for a moment); an unreadable one keeps its mark and fails the run. A mark of the older format (no attempt) is waited out by its time and then replaced; a mark that cannot be read fails the run; a mark is written to a dot-named temporary, flushed, renamed and its folder flushed; a sweep takes `flock -n -E 200` on `<state>.lock` (where flock is installed): 200 is another sweep holding it: a clean end while the holder (the lock file's time is its start, touched once it has the lock) is younger than `cooldownMinutes`, an error past it (a hung sweep); any other status is an error. The service has `TimeoutStartSec=10min`, which ends a hung sweep and frees the lock. Each sweep removes the `.tmp.*` marks a cut write left, and a pod whose uid is not a uid is not judged and fails the run. A flush uses `sync` on files and the folder where `sync --help` says it takes files (coreutils), and then a failed sync fails the write; elsewhere a plain `sync`. A pod whose creation time cannot be read fails the sweep and prunes nothing. grep's status is checked in every place it is read (1 is no match, anything else stops the sweep before a roll or a deletion), so the injector adds the
  sidecar. A pod owned by a Job or by nothing is reported, not rolled, and fails the run; a workload is rolled at most once per `cooldownMinutes`
  (a mark file under `/var/lib/pronto/dapr-heal`), since a roll replaces pods one by one, and a pod of it still bare past the cooldown, of any age (the injector injects nothing for it, or the rollout is stuck: OnDelete, paused, an ordered StatefulSet), is an
  error and fails the run, never a second roll; each run removes the mark of every workload with no bare pod, so a later outage is a new incident, but only after a complete inventory (a ReplicaSet that could not be read fails the run and prunes nothing) and a mark that cannot be removed fails it too; with the injector down it rolls nothing and fails the run
  (rolling would make more bare pods), so `host.nu apply --check` reports the job as failed its last run. `--dry-run` only says (it makes no state folder). It reads
  `/etc/pronto/dapr-heal.env` (`KUBECTL` (`/usr/local/bin/k3s kubectl` or `/usr/local/bin/kubectl`: `daprHeal.kubectl` is one of `k3s kubectl` or `kubectl`, mapped by host.nu to those fixed commands, never a program the host JSON names), `NAMESPACES`, `GRACE_SECONDS`, `COOLDOWN_MINUTES`), from `#Host.daprHeal`, which is opt-in (`daprHeal?`: a host that is not a k3s node gets no timer); a host that drops it has the timer disabled and stopped and the four files removed by `apply`, and `--check` reports them as drift. Its cases are
  `tests/unit/daprheal.cue` (the real script on a stand-in kubectl).
- `disk-watch.sh` (PRONTO-2061): the host's own disk alarm, on its own timer (`pronto-disk-watch.timer`, every minute). The 2026-11-27
  outage evicted every pod, alerting too, so nothing said the disk was filling and the node sat down from 01:11 to 06:00 BRT. The job runs
  on the host, with no pod, Prometheus or tunnel to lose: it reads `df -P` of each of `diskWatch.mounts` (default `/`, `/var/lib/containerd`,
  `/var/lib/rancher`; two paths on one filesystem are one disk) and posts to `notifyUrl` (ntfy style: `curl -d`) when a filesystem reaches
  `thresholdPercent` (75), once per crossing and again every `renotifyMinutes` (360) while it stays over. A mark per mount, written only once
  the post succeeded, says it was told; it is dropped when the use falls 3 points under the line, so a disk hovering at it is one crossing.
  A failed post, or a mount df cannot read, fails the run (so `apply --check` reports the job as failed) and is tried again next minute: the
  watcher never goes quiet on an error. `notifyUrl` has no default (a node names its channel) and must be off the node: a channel behind the node's
  own tunnel is down with it. It is a secret (a random topic; anyone holding it can post), so `/etc/pronto/disk-watch.env` is mode 600 and the URL
  carries no app names. The unit runs as a dynamic user, not root (settings from `EnvironmentFile=`, read by systemd as root; marks in
  `StateDirectory=pronto/disk-watch`; no capabilities, `ProtectSystem=strict`, a 120 s timeout), and curl takes the URL from its config on stdin, so
  it is in no process's arguments. `diskWatch.thresholdPercent` must be under the line the kubelet evicts at when `kubelet` is set. `diskWatch?` is opt-in; a host that drops it has the timer disabled and the four files removed by `apply`. `--dry-run`
  says what it would post.
- `#Host.critical` (PRONTO-2061): `workloads` (at most 8; `namespace`, `kind` Deployment, StatefulSet or DaemonSet, `name`; not a Studio tenant's
  namespace) that must run under `system-cluster-critical` or `system-node-critical`, so the kubelet evicts everything else first. `host.nu apply`
  (also `--check`) reads each with `kubectl get ... -o jsonpath` and reports one that is gone or has another class as drift ending `not set by apply`:
  the class is set by the workload's own manifest, in the repository that deploys it, so `apply` exits 1 and says so. A cluster that cannot answer
  is an error, never a clean check. Keep the list short: a node whose every pod is critical has none to evict first.
- `#Host.imageCron.remove` (PRONTO-3643): files the node's image put in `/etc/cron.hourly`, `/etc/cron.daily` or `/etc/cron.weekly` that this node does not
  want (a VPS image may ship an hourly `free`, which drops the page cache, and an hourly `fstrim`; either runs at the same minute every hour, whatever the node is
  doing, and a database on it feels the burst). Each path is a file directly under one of the three folders, named with letters, digits, `.`, `_` or `-` (CUE
  refuses `..`, a subfolder or another folder); the default is none, so a host that does not say it changes nothing. `host.nu apply` moves each listed file that
  exists to `/var/lib/pronto/retired/<same path>` (mode kept, nothing deleted); `--check` names each one it would move and says the host is as declared once none remain.
  A path already retired, or never there, is fine. The rollback is the value removed: `apply` moves any file under `/var/lib/pronto/retired/etc/cron.*` whose path is
  no longer listed back to where it was, and stops with the retired copy kept if the image has put a file there again. Runbook: set
  `imageCron: remove: ["/etc/cron.hourly/free", "/etc/cron.hourly/fstrim"]` in the node's values, run `host.nu apply --check --node user@host` (it lists the two files),
  then `apply` (no restart and no systemd reload needed), and read `/etc/cron.hourly` on the node afterwards. The weekly `fstrim.timer` (a systemd timer, not a cron file)
  stays, so the disk is still trimmed once a week.
- `host.nu`: `render <host.json>` gives the files (each job's script, env file from the values, service and timer: the cleanup's, the
  Dapr repair's when the host says `daprHeal`, and the disk alarm's when it says `diskWatch`); `apply <host.json>
  [--node user@host] [--check]` writes what drifted (each file whole beside itself, then renamed), reloads systemd and enables the timer, or with
  `--check` only says and exits 1. Each read, write and systemctl call is an ssh login of its own (BatchMode, a connect timeout), none retried.
- `kubelet.nu`: `apply <host.json> [--check] [--node user@host]` sets the kubelet's args from `#Host.kubelet`: max pods, the full
  `evictionHard` map (`memory.available`, and `available` and `inodesFree` of nodefs and imagefs: a partial `--eviction-hard` drops the
  kubelet's other defaults, so CUE refuses a map missing one), an absolute `evictionMinimumReclaim` (k3s's default of 10% is about 39G of a
  387G disk, which evicting every pod did not free), image GC before eviction, and `containerLogMaxSize`/`containerLogMaxFiles`. It writes
  `/etc/rancher/k3s/config.yaml.d/max-pods.yaml` whole beside itself and renames it, restarts k3s only when that changed, and checks what the
  running kubelet reports (configz). A pending marker and a backup, made before the rename and removed only once the kubelet is known good,
  let the next run finish or roll back an apply that stopped, also when k3s is down (the marker's existence says so; a value other than
  `had` or `none` stops the rollback with everything kept); an unreadable configz (a failed request, an empty answer) restarts nothing
  unless a marker is waiting; a rollback restarts k3s and checks the kubelet answers, or keeps the marker. `maxPods` has no default: a default
  would write k3s's 110 over a node that runs more. `KUBECTL` (the kubectl the node's shell runs, with its kubeconfig) is set by the caller.
  It finds its own node with its first read of the kubelet's config, by the addresses the host has (never by its hostname: k3s lowercases it and `--node-name` sets any name). The API server not answering, or listing no node, is an unreadable read like a configz that fails (retried within the same limits). A list that was read and names no node with an address the host has, or several, or host addresses that could not be read, refuses, and the run ends on it only while it has written and restarted nothing: after its first write or restart the same answer is one more unreadable read, so the wait, the rollback and their messages apply. With an earlier apply's marker the node is looked up once first: a list that does not fit refuses before any restart, and the marker stays until the list is fixed; an API server that does not answer lets a pending rollback go on (unless the marker is `had` or `none` and the file differs from #Host, when the preflight needs the API server and stops the run first; with `rollback-had` or `rollback-none` the rollback still runs). It then reads that node's own configz, and refuses (nothing changed) when it
  cannot: a wrong `KUBECTL` or missing rights would otherwise cost two restarts at every run (worst case an apply restarts k3s twice, for the new file and for a rollback;
  an unreadable kubelet costs none). It takes a lock (a directory holding the node's boot id, touched at every poll and restart; taken over after a
  reboot or when untouched for twice the longest gap), refuses when another file under `/etc/rancher/k3s/config.yaml{,.d}`, the k3s unit or its
  environment files set `kubelet-arg`, and refuses a restart into a disk, inodes or memory (under twice the threshold) already past the new eviction line.
  The thresholds bound the damage when a disk fills; what prevents it is `docker-gc.sh`. k3s's unit has `KillMode=process` (read from the unit
  on the node, not confirmed by a restart): a restart should stop k3s alone and leave the containers running; it is run under `timeout 180`.
  Time limits (`limits` in `kubelet.nu`, the only place the numbers are written): each wait has its own, started when it starts: 3 minutes
  for a read of the kubelet's config before anything is written, or after a file is rewritten without a restart (out of time before a
  write: nothing changed), 5 for the kubelet to report the args after a restart (checked after each read, so it always reads once), 5 for the
  kubelet to answer after a rollback. A limit stops the next poll, never a call in flight. Typically that is up to about 19 minutes for a run:
  3 + 5 + 5 of waiting and two restarts of up to 3 minutes. That is not a hard bound: the lock, the scan for other `kubelet-arg`, the lookup of the node before a marker is finished, the preflight,
  the install and the settle are not counted, and a poll in flight can take about 100 seconds. A rollback that runs out of its own is an error,
  never a success: the marker stays (and the backup, when there was a previous file), and the next run finishes it. A timeout says why the last
  read failed, whether this run restarted k3s, and what is on disk.
  `--check` has no limit of its own (it changes nothing).
  Every ssh has a connect timeout and keepalives, every kubectl a request timeout. Tests: `kubelet_test.nu` (fake ssh, sudo, tee, systemctl,
  df and kubectl).
  Two opt-in hardening values (PRONTO-1935), both off unless a node says them: `seccompDefault: true` (the kubelet's `--seccomp-default`: a pod with no seccomp profile runs under the runtime's default; check `kubectl get pods -A -o json` for pods without one first) and `denyServiceExternalIPs: true` (the API server's `DenyServiceExternalIPs` admission plugin, CVE-2020-8554, written as `kube-apiserver-arg: enable-admission-plugins=NodeRestriction,DenyServiceExternalIPs` in the same file, so the same apply and restart set it, and another file that sets `kube-apiserver-arg` refuses as one that sets `kubelet-arg` does). The kubelet's `configz` shows `seccompDefault`; the plugin is checked by hand: a Service with `externalIPs` is refused (`kubectl create --dry-run=server`).

  **Runbook: turning the hardening values on (PRONTO-1935).** The node's owner runs it; nothing here is run by a pull request. k3s restarts, so choose a quiet moment (pods keep running through a k3s restart, and the API is down for about a minute).
  1. *Before.* Say the k3s version (`k3s --version`): `seccompDefault` needs v1.27 or later, and the apply refuses an older one. List Services that already hold `externalIPs`, which the plugin would refuse on any later update: `kubectl get svc -A -o json | jq -r '.items[] | select(.spec.externalIPs != null) | .metadata.namespace + "/" + .metadata.name'` (none is expected; a node's own LoadBalancer addresses are `status`, not `spec.externalIPs`). For `seccompDefault`, list the pods that name no profile, which will run under `RuntimeDefault`: `kubectl get pods -A -o json | jq -r '.items[] | select(.spec.securityContext.seccompProfile == null) | .metadata.namespace + "/" + .metadata.name'` (a container's own `securityContext.seccompProfile` also counts), and say which of them break.
  2. *Set the values* in the node's `#Host.kubelet` (`seccompDefault: true`, `denyServiceExternalIPs: true`) and regenerate its `node-host.json`.
  3. *See what would change, with nothing written:* `KUBECTL=... nu node/host/kubelet.nu apply generated/node-host.json --check --node user@host` (exit 1 and "differs" is expected before the first apply).
  4. *Apply:* the same without `--check`. It writes the one file, restarts k3s once (also when only `denyServiceExternalIPs` changes: the kubelet's configz does not show API server args), and reads the kubelet's config back (`seccompDefault` is not in configz, a kubelet flag shows there as false: it reads the node's `k3s.io/node-args` annotation instead). A kubelet that does not report the values gets the previous file back and a second restart.
  5. *Verify the plugin by hand:* `kubectl create --dry-run=server -f - <<'EOF'` with a Service whose `spec.externalIPs` is `["192.0.2.1"]` is refused ("externalIPs ... denied" / "DenyServiceExternalIPs"); the same Service without `externalIPs` is accepted.
  5b. *Verify `seccompDefault` by hand:* run a one-off pod that names no seccomp profile and read its process status: `kubectl run seccomp-check --image=busybox:1.36 --restart=Never --command -- sleep 60`, then `kubectl exec seccomp-check -- grep Seccomp: /proc/1/status` prints `Seccomp:	2` (filter mode; `0` means the pod runs unconfined and the kubelet did not take the flag), then `kubectl delete pod seccomp-check`. The apply's own check reads the `k3s.io/node-args` annotation, which says what k3s started the kubelet with, not what a pod gets.
  6. *Roll back:* set the values to `false` (or remove them) and apply again: the file loses its `kube-apiserver-arg` block and its `seccomp-default` arg, and k3s restarts once more. If the node does not come back, the previous file is the `.prev` beside it (`/etc/rancher/k3s/config.yaml.d/max-pods.yaml.prev`) while a `.pending` marker exists: `apply` finishes or undoes it.
- `k3s-apply.nu` (PRONTO-896): what `kubelet.nu` and `registries.nu` share, once, because both write one file k3s reads only at its start
  and must never leave the only node with a file its k3s did not take. **One lock for both** (`/etc/rancher/k3s/pronto-host.lock`, a
  directory holding the node's boot id and this apply's own token, touched at every poll and restart; taken over after a reboot or when
  untouched for twice the longest gap, never under 10 minutes), so a kubelet apply and a registries apply never restart k3s over each other.
  **Two takeovers of one stale lock never both win** (PRONTO-2110): taking, touching and releasing the lock each run under a node-side `flock`
  (`pronto-host.lock.takeover`, held for those few commands, never for the apply: every step of an apply is its own ssh login, so a flock
  of the whole run would need a connection or a daemon kept open on the node), so judging a lock stale and replacing it is one step, and a
  second takeover finds the winner's fresh lock and is refused. **An apply that lost its lock stops**: the token is checked on every touch
  and every release, so a run whose lock was taken over (it sat untouched past the limit) stops at its next heartbeat with an error, and
  never removes the winner's lock. Without `flock` on the node the apply refuses, nothing changed. The lock older copies of
  `kubelet.nu` take (`config.yaml.d/max-pods.yaml.lock`) is taken first, with it, and both are released on every exit (it can go once no
  older copy is in use); and **an apply refuses while the other script's `.pending` marker exists** (its file was installed and never checked,
  and this restart would load it), naming the script to run first, unless this script's own marker exists too (each then finishes its own file); the install (the backup
  `<file>.prev` (a plain `cp` under umask 077 when the file is private, so it is 0600 from its first byte) and the pending marker `<file>.pending`, each made through a temporary file, synced and renamed; the new file renamed over the
  live one; a failed sync after the rename keeps both); the restart (under `timeout 180`); the settle (the marker goes first, then the backup);
  and the rollback (the marker says `rollback-had` or `rollback-none` first, so a run stopped halfway finishes it). Every ssh has a connect
  timeout and none is retried: ssh's own failure (255) stops the run and makes no further login.
- `registries.nu` (PRONTO-896): `apply <host.json> [--check] [--node user@host]` writes k3s's `/etc/rancher/k3s/registries.yaml` from `#Host.registries`
  (opt-in: a host that says none keeps the file it has): `mirrors` (a registry's `endpoint` list) and `configs` (`auth` with a `username` and
  a `passwordFile`, `tls.insecureSkipVerify`), each registry named as k3s reads it (a host with its port, or the one `*`; `registry-1.docker.io` is refused, since k3s reads it as `docker.io`). k3s reads the file once,
  at its start, so a change restarts it (its unit's `KillMode=process`: only k3s stops, containers stay), and only a change does. **No password is in
  CUE, in the exported host.json or on the Mac**: `passwordFile` names a file on the node under `/etc/pronto`, mode 0600 and root's, in a folder that is
  root's and that the group and others cannot write, one line (a GCP key is one line when compact, `jq -c`); `apply` sends a template with a
  placeholder, and the node's own script reads the file and writes its content as a YAML single-quoted scalar (each quote doubled) beside the live
  file. **The node compares the two files and says only "same" or "differs"**: no hash and no content leaves it, and a refusal names a path.
  The write path compares the bytes with `cmp` (exit 2 or more is an error, never "same"); `--check` hashes both on the node and needs 64 characters
  from each, and exits 1 on drift. The rules `#Registries` holds: something to write; no `*.suffix`, no second colon, a port from 1 to 65535; a username
  that starts with a letter or `_` and holds only letters, digits and `_ . $ + -` (`robot$ci`, `org+bot`, not a word YAML reads as a boolean);
  no `insecureSkipVerify: true` beside credentials; no `http://` endpoint, except to the node itself (127.x or localhost), for a host that has
  credentials. `insecureSkipVerify: true` without credentials is allowed, and `apply` and `render` warn. It refuses, with nothing changed, a password
  file that is missing, a link, not mode 0600 and root's, in an unsafe folder, empty, of more than one line or holding a control character, a k3s
  that is not healthy (its unit active and `k3s crictl info` answering: it is never restarted into a file nobody has checked), and another apply
  holding the lock. The file is written whole beside itself and renamed; the backup (`registries.yaml.prev`, 0600) and the marker (`.pending`: `had` or
  `none`) are made before the rename and removed only once k3s is healthy, which is polled whatever the restart command returned (a slow start is
  not a failed one). A restart command that failed (even `timeout 180` cutting it short) while k3s answers settles only if k3s is a new process
  since the file was put in place (`systemctl show k3s -p InvocationID`, read before the restart and after it answers); otherwise the marker stays and
  the next apply restarts again. If k3s does not answer the previous file is put back, k3s restarts and is checked again: **at most two restarts for
  a change, and one more first when an earlier unchecked file had to be loaded**. A run that
  finds the marker restarts k3s once to load the file it cannot know was loaded, and checks it. After a dropped ssh once the file may be installed (at the install itself, at the restart or the check, also while finishing an earlier marker or an
  interrupted rollback) it says what was left and to run the same command again, and prints no command for the node: `registries.yaml.pending` holds `had` or `none` (the new file was installed and not checked) or `rollback-had` or `rollback-none` (a rollback began), and `registries.yaml.prev` is the old file, kept until k3s answers, so nothing is lost. The rerun reads the marker and finishes the apply or puts the old file back, once the locks have been untouched for 10 minutes; if the other script's marker exists too, it names that script to run first. A staged `registries.yaml.new` (it holds the key)
  a drop leaves is named in the error and removed at the start of the next apply.
  A registries file whose content is right and whose mode is wider than 0600 is set to 0600, with no restart, and says "nothing restarted".
  `render <host.json>` prints the file with each password a placeholder, vetted first.
  `extract --host <registry> --to <file> [--node user@host]` moves the password of an inline `configs` entry into a file of its own on the
  node (under `/etc/pronto`, 0600; it never overwrites one, links a private temporary file to it, leaves an existing folder's mode alone and makes
  a new folder 0700; it reads only the one-line single-quoted form `apply` writes), so the key goes from the file to its own without leaving the
  node: the one-time step before the first `apply` of a node whose file holds it inline.
  **Limits.** The check proves k3s started on the file, not that a credential is valid (a pull from each registry is not tried). `apply` does not
  notice a file changed without a restart as not loaded: it compares files, not what k3s runs, so `--check` says "same" for a
  change that k3s has not read yet; restart k3s (or run an apply that changes something) after changing the file. The password is also copied by k3s
  into its generated containerd config (`config.toml` under `/var/lib/rancher/k3s/agent/etc/containerd/`), which is protected by the agent folder's
  mode and which this module does not manage. Run it with no release running, as `kubelet.nu`. What k3s itself checks (read in its source): a registry
  name is any string (`*` is the default; anything else is matched as the endpoint's host and port, so a `*.suffix` would never match), credentials
  are those of the config keyed by the endpoint's host, never inherited from `*`, and nothing about a username is validated: the rules above are this
  repository's, stricter than k3s's.
  Cases: `tests/unit/registries.cue` (suite `registries`: the real script in nu on a fake ssh, sudo, systemctl and k3s).
- **Dapr control plane** (`dapr.nu`, PRONTO-3569): `render <host.json>` and `apply <host.json> [--check] [--only operator|sentry|injector|placement] [--placement-to-zero] --node user@host`
  size the Dapr control plane in `dapr-system` from `#Host.dapr` (opt-in): `ha` (default `false`), one replica each of the operator,
  sentry, the injector and placement (3 each when `ha`; placement 1 or 3, a raft group), the scheduler at 3 (the chart runs it at 3
  whatever `global.ha.enabled` says, and has no HA setting of its own), and `version`, which is the engine's `#Operators.dapr`.
  The objects are a vendored rendering of Dapr's Helm chart (`dapr/<version>.cue`, `helm template` with the chart's defaults and
  `global.ha.enabled=true`, the shape a node is installed with), written by `dapr-vendor.nu` on a dev machine
  (`./saytw --script tools.nu nu node/host/dapr-vendor.nu <version>`; the same chart gives the same bytes), without the CRDs, the
  Namespace, the `dapr-trust-bundle` Secret and ConfigMap (sentry writes them), the webhook's `caBundle` (the injector writes it) and
  the `default` namespace's `secret-reader` Role and RoleBinding. `dapr/dapr.cue` sets the replicas and placement's `--initial-cluster`
  (exactly the members it runs) and, with `ha` off, leaves out the four disruption budgets the chart renders only under HA. A node whose
  control plane came from `helm template | kubectl apply --server-side` has every field under the field manager `kubectl`, so both the
  apply and the check use it (`--server-side --field-manager=kubectl`): the objects are taken over with no conflict, and what the chart's
  objects do not send stays with its writers. Before anything, `--check` too, it refuses when the trust bundle is missing or lacks a
  non-empty `ca.crt`, `issuer.crt` or `issuer.key` (it reads the keys' names on the node, never their values), or when a workload's
  live `app.kubernetes.io/version` is not `version` (it sizes a version, it upgrades none). `--check` is `kubectl diff --server-side` and a
  server dry run of each delete, and exits 1 on any difference. `apply` writes the objects the components share, then each component's
  workload and waits for its rollout, then deletes the four HA budgets, each with the uid and resourceVersion it read (as
  `engine/cluster.nu`). `--only` applies one component's workload alone (a component is one `dapr/dapr.cue` sizes); `--only scheduler`
  is refused. Placement's raft log on the `raft-log-dapr-placement-server-<n>` claims names the peers it ran with, so a write that
  changes the number of peers (a shrink or a grow) is refused unless placement runs 0 replicas and no raft-log claim is left, and
  `--check` says which. `--placement-to-zero` gets there: it applies placement's StatefulSet with `replicas: 0` and its live peers kept,
  server-side as `kubectl`, waits for its pods to go, and deletes no claim (`--check` with it diffs that step alone). Never `kubectl
  scale` a Dapr workload: it moves `.spec.replicas` to the manager `kubectl` with operation Update, and every later server-side apply
  of another count conflicts on it (an apply of the same count shares it, it does not take it back). Each kubectl is an ssh login of
  its own; ssh's own failure (255) stops the run with no retry. `host.nu apply` never calls it. Cases: `tests/unit/dapr.cue` (suite
  `dapr`: the rendering, held to fixtures of a live install in `dapr/fixtures/`, and `apply` on a fake ssh and kubectl,
  `tests/unit/dapr_kubectl.js`, that keeps the namespace's state and who owns each replica count).

  **Runbook: turning HA off.** The node's owner says yes first, and no release runs. Run every step from the repository that holds the
  node's values, with its `node-host.json`; nothing here is run by a pull request.
  0. *Before.* Back up the namespace (`kubectl get all,pdb,sa,role,rolebinding,svc,configuration -n dapr-system -o yaml`, kept off the
     node). Record the sha256 of the trust bundle's `ca.crt` and `issuer.crt` and of the webhook's `caBundle`: hashes only, never the
     contents (`kubectl get secret dapr-trust-bundle -n dapr-system -o jsonpath='{.data.ca\.crt}' | sha256sum`). Run
     `nu node-host/dapr.nu apply node-host.json --check --node user@host`: the only differences are the replicas of the operator, sentry,
     the injector and placement, placement's `--initial-cluster`, and the four budgets to retire. The scheduler shows no difference.
  1. *Operator, 3 to 1:* `apply ... --only operator`. Check: 1/1 ready, its restart count holds, its leader lease is renewed.
  2. *Sentry, 3 to 1:* `apply ... --only sentry`. Check: the trust-bundle hashes are unchanged, and a daprd log shows a certificate
     renewal with no TLS errors.
  3. *Injector, 3 to 1:* `apply ... --only injector`. Check: the `caBundle` hash is unchanged; `kubectl create --dry-run=server` of a pod
     with `dapr.io/enabled=true` comes back with a `daprd` container; `pronto-dapr-heal` does not fail.
     Steps 1 to 3 only scale: the cases hold each pod template equal to the live one, so the pod that stays is not restarted.
  4. *Placement, 3 to 1, last.* `apply ... --placement-to-zero` (`--check` first: only placement's `replicas` goes to 0), which waits
     for its pods to go. Then delete the three `raft-log-dapr-placement-server-<n>` claims by hand (`kubectl delete pvc -n dapr-system
     raft-log-dapr-placement-server-0 raft-log-dapr-placement-server-1 raft-log-dapr-placement-server-2`: pod 0's log still names three
     peers and would never reach a quorum). `apply ... --check --only placement` now says the apply may; run `apply ... --only placement`. Actors are down for about a minute while the placement tables rebuild from the sidecars. Check:
     pod 0 is Ready and logs that it is the leader, and the sidecars log that the placement table was updated.
  5. *Retire the budgets:* `apply` with no `--only` (it changes nothing else now, and deletes the four budgets). Then watch for a day:
     the load, PSI, the lease count in `dapr-system`, and k3s restarts.
  *Roll back:* set `ha: true` and run the same steps; placement again needs `--placement-to-zero` and the claims removed first.
- `export/`: `cue export ./node/host/export -e files --out json`, what `bin/pronto-node --host <dir>` writes into `<dir>/node-host/`, byte for byte.
  A repository pins this repository's merge in a file of its own (`.github/node-host.pin`), apart from the engine's, so a host change
  does not regenerate every app's `node/`.

Tests: `./saytw --script tools.nu cue vet -c ./node/host` and `./saytw --script tools.nu nu node/host/host_test.nu` (a fake docker and systemctl, a temp root); `registries.nu`'s are cases, `deno test --allow-read --allow-write --allow-env --allow-run --allow-net tests/unit.ts -- registries`; `dapr.nu`'s with `-- dapr`.
