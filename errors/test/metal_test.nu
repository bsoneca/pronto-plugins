# GlitchTip's objects on a metal cluster (errors/metal.nu manifests), and its database's backups (common/db_backup.nu):
#   ./saytw --script tools.nu nu errors/test/metal_test.nu
use std/assert
use ../metal.nu

let docs = (metal manifests --domain errors.example.com | split row "---\n" | each { from yaml })
let cluster = ($docs | where kind == Cluster | first)
assert ($docs | where kind in [ObjectStore ScheduledBackup] | is-empty) "no backup unless asked"
assert equal ($cluster.spec.plugins? | default []) []

# With --backup: an ObjectStore at the bucket read with the operator's keys, a nightly base backup, 30 days kept, the plugin
# archiving the WAL; the Cluster gains the plugin alone.
let bk = (metal manifests --domain errors.example.com --backup s3://bucket/errors-db --backup-endpoint https://s3.example.com | split row "---\n" | each { from yaml })
let store = ($bk | where kind == ObjectStore | first)
assert equal $store.metadata.name errors-db-backup
assert equal [$store.spec.configuration.destinationPath $store.spec.configuration.endpointURL $store.spec.retentionPolicy] [s3://bucket/errors-db https://s3.example.com 30d]
assert equal $store.spec.configuration.s3Credentials.accessKeyId {name: errors-db-backup-s3, key: ACCESS_KEY_ID}
let sched = ($bk | where kind == ScheduledBackup | first).spec
assert equal [$sched.cluster.name $sched.method $sched.schedule] [errors-db plugin "0 0 6 * * *"]
let bcluster = ($bk | where kind == Cluster | first).spec
assert equal $bcluster.plugins [{name: barman-cloud.cloudnative-pg.io, isWALArchiver: true, parameters: {barmanObjectName: errors-db-backup}}]
assert equal ($bcluster | reject plugins) $cluster.spec "the backup adds only the plugin to the Cluster"
assert error { metal manifests --domain errors.example.com --backup s3://bucket/errors-db }

# The metrics' scrape reaches the database, which archiver and backup alerts read.
let np = ($docs | where kind == NetworkPolicy and metadata.name == errors-db | first)
assert (($np.spec.ingress | where {|r| ($r.ports | get port) == [9187] } | length) == 1) "the metrics' scrape reaches the database"

# GlitchTip ignores a variable it does not read, and a retired one too: version 7 ignores the retired
# retention names and falls back to its 90 days. So every variable metal.nu gives it is one the pinned
# version reads. glitchtip_env.json lists them for one image, digest included (regenerate it with
# glitchtip_env.nu when metal.nu's image changes), and a list made for another image fails here.
let gt = (open ($env.FILE_PWD | path join glitchtip_env.json))
let pod = ($docs | where kind == Deployment and metadata.name == glitchtip | first).spec.template.spec
let containers = ($pod.containers ++ ($pod.initContainers? | default []))
assert ($containers | all {|c| ($c.envFrom? | default []) | is-empty }) "metal.nu names each variable; envFrom would hide some from this check"
let pinned = ($containers.0.image)
assert equal $gt.image $pinned "errors/test/glitchtip_env.json is for another image than the one metal.nu pins: run errors/test/glitchtip_env.nu"
assert (($gt.known | length) > 100) "the list of variables GlitchTip reads is empty"
let given = ($containers | get env | flatten | get name | uniq)
let retired = ($given | where {|n| $n in $gt.retired })
assert ($retired | is-empty) $"metal.nu gives GlitchTip ($pinned) variables it retired, so it ignores them: ($retired | str join ', ')"
let unknown = ($given | where {|n| $n not-in $gt.known })
assert ($unknown | is-empty) $"metal.nu gives GlitchTip ($pinned) variables that are not in glitchtip_env.json: ($unknown | str join ', '). If GlitchTip does read one, add it to the extra list in glitchtip_env.nu, with where it reads it."
assert equal ($containers.0.env | where name == GLITCHTIP_EVENT_RETENTION_DAYS | get value) ["30"] "error events are kept 30 days"

print "errors metal_test: ok"
