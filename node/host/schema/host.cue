// What any pronto node's host holds, whatever it runs (node/host/README.md): a node that is a lab for
// hundreds of apps needs these bounds written once, with defaults, and each node only its own values.
// Written byte for byte into a repository by `bin/pronto-node --host`; a node's file unifies #Host with its values.
package schema

import (
	"list"
	"strconv"
	"strings"
	"struct"
)

#Host: {
	dockerGC: #DockerGC
	// Files the node's image put in /etc/cron.{hourly,daily,weekly} that this node retires (host.nu moves them aside, never deletes). None by default.
	imageCron: #ImageCron
	// Opt-in: a host that is not a k3s node (no kubectl, no Dapr) holds no repair timer.
	daprHeal?: #DaprHeal
	kubelet?: #Kubelet
	// Opt-in: a host that cannot reach a notification channel says none.
	diskWatch?: #DiskWatch
	// Opt-in: a host with no k3s names no workloads.
	critical?: #Critical
	// Opt-in: a node says the registries its k3s pulls from; one that does not keeps the file it has (registries.nu).
	registries?: #Registries
	// Opt-in: the Dapr control plane's size (dapr.nu, a staged command of its own; host.nu apply never touches it).
	dapr?: #Dapr
	// Opt-in: k3s and the system are kept a share of the CPU (PRONTO-3783): system.slice is raised to this weight, so the whole of
	// it (k3s.service and the OS services) competes with kubepods.slice at that weight (host.nu render). Absent, host.nu renders
	// nothing of the kind and apply removes the drop-in where a node still has it.
	systemSlice?: #SystemSlice
	// The alarm rings before the kubelet evicts: the kubelet evicts at (100 - evictionHard) percent used.
	if kubelet != _|_ {
		diskWatch?: thresholdPercent: <(100 - kubelet.evictionHard.nodefs) & <(100 - kubelet.evictionHard.imagefs)
	}
}

// Cron jobs a node's image ships that a node does not want: a job in /etc/cron.hourly (a drop_caches, an fstrim) runs on every node of that image at the
// same minute, whatever the node is doing. `remove` lists the files; host.nu apply moves each to /var/lib/pronto/retired/<same path> (mode kept), so a
// rollback (the path no longer listed) moves it back. A file directly under one of the three folders, named plainly: no `..`, no subfolder.
#ImageCron: {
	remove: *[] | [...#ImageCronFile]
}

#ImageCronFile: string & =~"^/etc/cron\\.(hourly|daily|weekly)/[A-Za-z0-9._-]+$" & !~"/\\.{1,2}$"

// The node's kubelet, set by kubelet.nu (README.md, "The node host"): how full the disk may get before pods
// are evicted, and how much a log may grow. k3s's defaults evict at 5% free (nodefs and imagefs only) and then reclaim 10% more, about 39G
// of a 387G disk, which evicting every pod did not free (the 2026-11-27 outage), so the amounts are absolute.
// A partial --eviction-hard drops the kubelet's other defaults (memory.available<100Mi, nodefs.inodesFree<5%, ...), so
// every threshold is written, and none has a default: a node says each, and a map missing one is refused.
#Kubelet: {
	// How many pods the node runs: said, with no default, since a default would write k3s's 110 over a node that runs
	// more and strand its pods Pending. The node's pod range bounds it: k3s gives the node a /24 of the cluster CIDR,
	// 253 addresses; a limit past it needs a wider range.
	maxPods!: int & >=110 & <=#PodAddresses

	// The thresholds under which the kubelet evicts: percent of the filesystem (or its inodes) free, and memory left.
	evictionHard!: {
		memory!:        =~"^[1-9][0-9]{1,3}Mi$"
		nodefs!:        #Percent
		nodefsInodes!:  #Percent
		imagefs!:       #Percent
		imagefsInodes!: #Percent
	}
	// What the kubelet frees once it evicts, beside the threshold, absolute.
	evictionMinimumReclaim!: {
		nodefs!:  =~"^[1-9][0-9]?Gi$"
		imagefs!: =~"^[1-9][0-9]?Gi$"
	}
	// Image garbage collection starts at high percent of the image filesystem used and stops at low, both before eviction.
	imageGC!: {
		high!: int & <=(95 - evictionHard.nodefs) & <=(95 - evictionHard.imagefs)
		low!:  int & >0 & <high
	}
	// The container log: each file's size, and how many the runtime keeps.
	containerLogMaxSize:  *"10Mi" | =~"^[1-9][0-9]{0,3}(Ki|Mi)$"
	containerLogMaxFiles: *5 | (int & >=2 & <=20)

	// Server-side backstops for tenant namespaces (PRONTO-1935), each opt-in: a node says it, since either one changes what the node
	// admits or runs, and a node's pods and Services must be checked first.
	//
	// The kubelet's --seccomp-default: a pod that names no seccomp profile runs under the runtime's default one (RuntimeDefault)
	// instead of Unconfined. Check what has no profile first: `kubectl get pods -A -o json`.
	seccompDefault: *false | bool
	// The API server's DenyServiceExternalIPs admission plugin (CVE-2020-8554: any Service's externalIPs captures the node's
	// traffic). It is a kube-apiserver argument, not a kubelet one, and is set in the same k3s config file as the kubelet's, by the same
	// apply and the same restart. It is added to NodeRestriction, which k3s enables, since the flag names the whole list.
	denyServiceExternalIPs: *false | bool

	// What the kubelet holds back for the OS and for itself, off the node's allocatable (PRONTO-3783), each opt-in and each of the
	// kubelet's own --kube-reserved / --system-reserved: written by kubelet.nu as kube-reserved=cpu=...,memory=... and
	// system-reserved=..., in the same file and the same apply as the args above. Neither has a default: a node says what its own
	// hardware needs. kine's SQLite is the node's own I/O and is starved by pods' CPU, so a node that runs it reserves a floor for
	// the processes it runs under.
	kubeReserved?:   #Reservation
	systemReserved?: #Reservation
	// A reservation past four CPU, in either one or in the two together, is refused: the kubelet would size the node's allocatable
	// below what the pods need, and every pod of the node would go Pending. The four is this schema's own bound, not the kubelet's.
	// The millicores of an absent cpu are none, and a whole core is 1000 of them (gcp/engine/schema/gcp.cue reads a container's limit
	// the same way). Each of the two is read through an alias of #Kubelet's own field, since a definition's attributes see no name from
	// where it is unified, and the refusal is one constraint on a field of its own: writing either reservation from a constraint is
	// reported as a cycle, whichever of the two it writes.
	_kr: kubeReserved
	_sr: systemReserved
	_kc: [if _kr.cpu != _|_ { [if strings.HasSuffix(_kr.cpu, "m") {strconv.Atoi(strings.TrimSuffix(_kr.cpu, "m"))}, 1000 * strconv.Atoi(_kr.cpu)][0] }, 0][0]
	_sc: [if _sr.cpu != _|_ { [if strings.HasSuffix(_sr.cpu, "m") {strconv.Atoi(strings.TrimSuffix(_sr.cpu, "m"))}, 1000 * strconv.Atoi(_sr.cpu)][0] }, 0][0]
	if _kc + _sc > 4000 || _kc > 4000 || _sc > 4000 {
		_reserved: error (strings.Join(["kube-reserved and system-reserved ask for ", strconv.FormatInt(_kc, 10), " and ", strconv.FormatInt(_sc, 10), " millicores of CPU, over the 4000 a node may hold back: the kubelet would leave its pods less than the node has"], ""))
	}
}

// CPU the kubelet holds back, and memory with it. Each half is optional, since a node may hold back memory only.
#Reservation: {
	cpu?:    =~"^[0-9]+m?$"
	memory?: =~"^[1-9][0-9]*(Mi|Gi)$"
}

// k3s and the system's own slice (PRONTO-3783, PRONTO-3791): on 2026-12-11 kine's SQLite was CPU-starved. k3s.service runs in
// system.slice, outside kubepods, so it competes for CPU only there. Its cgroup cannot be moved while the unit runs, and
// restarting k3s to move it is unsafe, so k3s stays where it is and system.slice is raised instead: at the root of the cgroup
// tree system.slice then competes with kubepods.slice, which measured on a 12-core node with no CPU reserved weighs 469 (about
// the allocatable cores times 39), so at 400 — with user.slice at its own default 100 — system.slice keeps about 41% of the CPU
// (about 5 cores of the 12) under full contention. host.nu render writes the drop-in that raises it; systemd reads
// a slice's CPUWeight at a daemon-reload, live, so no unit is restarted.
#SystemSlice: {
	// systemd's CPUWeight, 1 to 10000 (its own scale, not a percent).
	cpuWeight: int & >=1 & <=10000
}

// The addresses a node's pod range holds (k3s gives the node a /24 of the cluster CIDR): the most pods it can run.
#PodAddresses: 253

// Percent of a filesystem: at most a fifth free, so the kubelet evicts late but before the disk is full.
#Percent: int & >=1 & <=20

// The node's Docker disk, kept bounded: each release@k8s bakes its images with the node's dockerd
// (`bake --load`), tags them localhost:<port>/<app>-<service> and pushes them to the node's registry, and
// nothing removed them, until Docker held 200G and the node went down. A timer's job (docker-gc.sh)
// removes the tags refPattern names once last tagged over minAgeHours ago (a release's own are minutes old;
// the image's creation time is the epoch, so age is read from the tag), dangling images, and build cache
// past buildCacheGB; it fails when Docker still holds more than capGB.
#DockerGC: {
	minAgeHours: *6 | (int & >=1)
	// A bash ERE, kept inside single quotes in /etc/pronto/docker-gc.env, so it holds none.
	refPattern:   *"^localhost:[0-9]+/" | (string & =~"^\\^[^'\n]*$")
	buildCacheGB: *40 | (int & >0)
	// The default is not kept when it would not exceed the cache: a larger cache needs a larger cap said.
	capGB: (*120 | int) & >buildCacheGB
	// A systemd OnCalendar expression.
	// One line, and no backslash (a trailing one continues the line and breaks the timer): it is written into a unit file,
	// where a newline would start another setting.
	onCalendar: *"hourly" | (string & =~"^[^\n\r\\\\]+$")
}

// The Dapr sidecar kept on every pod that asks for one (PRONTO-2191): a pod created while the Dapr injector was down (the
// 2026-11-27 disk outage) is admitted with no daprd and stays so, and every call to its app's Dapr port is refused. A timer's job
// (dapr-heal.sh) finds each pod annotated dapr.io/enabled=true with no daprd container and rolls its Deployment, StatefulSet or
// DaemonSet once the injector has a ready replica, so the injector adds the sidecar; it does not touch a Job's pod or a pod of its
// own, looks only in `namespaces`, and rolls a workload at most once per cooldownMinutes; a pod created after that roll and still
// bare is an error, never a second roll.
#DaprHeal: {
	// How the repair runs kubectl as root on the node: one of the supported launchers, which host.nu maps to a fixed command (an absolute
	// path under /usr/local/bin, root's), never a program the host JSON names.
	kubectl: *"k3s kubectl" | "kubectl"
	// The operator's namespaces, the only ones swept: a tenant's (Studio's `studio-<owner>-<app>-<hash>`) must not be able to
	// trigger a roll or turn the check red, and dapr-system and the system namespaces are not apps. Names, not patterns; none is assumed (a node says its own, as `#Kubelet.maxPods`).
	namespaces!: [#OperatorNamespace, ...#OperatorNamespace]
	// A pod younger than this is not judged.
	graceSeconds: *120 | (int & >=30)
	// How long after rolling a workload it is not rolled again.
	cooldownMinutes: *30 | (int & >=5)
	// A systemd OnCalendar expression; every five minutes by default. One line and no backslash, as dockerGC's.
	onCalendar: *"*:0/5" | (string & =~"^[^\n\r\\\\]+$")
}

#OperatorNamespace: string & =~"^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" & !~"^(default|dapr-system|kube-system|kube-public|kube-node-lease)$" & !~"^studio-"

// The host's own disk alarm (PRONTO-2061): every pod of the 2026-11-27 outage was evicted, alerting with them, so nothing said the
// disk was filling. A timer's job (disk-watch.sh) runs on the host, with no pod, Prometheus or tunnel to lose: it reads the use of each
// of `mounts` and posts to `notifyUrl` when one reaches `thresholdPercent`, once per crossing, and again every `renotifyMinutes` while
// it stays over. The URL must lead off the node (a channel behind the node's own tunnel is down with it), and is the only way the node
// reaches the operator, so it is said, with no default: a node names its channel. It is a secret (anyone holding it can post to the
// channel), so its settings file is readable by root alone.
#DiskWatch: {
	// Paths whose filesystems are read: two on one filesystem are one disk.
	mounts: *["/", "/var/lib/containerd", "/var/lib/rancher"] | [#Mount, ...#Mount]
	thresholdPercent: *75 | (int & >=10 & <=99)
	renotifyMinutes:  *360 | (int & >=5)
	// An https URL with no quote, backslash, space or control character (it is written single-quoted into a settings file that systemd parses).
	notifyUrl!: =~"^https://[^'\"\\\\\\s\\x00-\\x1f\\x7f]+$"
	// A systemd OnCalendar expression, every minute by default; one line and no backslash, as dockerGC's.
	onCalendar: *"minutely" | (string & =~"^[^\n\r\\\\]+$")
}

// Written plainly: no `//`, no `.` or `..` segment (a path that names another through them would slip the list below). Not under /home, /root,
// /run/user, /tmp, /var/tmp, /dev, or the private state of a dynamic user (/var/lib/private, /var/cache/private, /var/log/private): the unit hides them
// (ProtectHome, PrivateTmp, PrivateDevices, DynamicUser), so df would read the
// unit's own empty view and the alarm would watch the wrong disk.
#Mount: string & =~"^/[A-Za-z0-9._/-]*$" & !~"//" & !~"(^|/)\\.{1,2}(/|$)" & !~"^/(home|root|run/user|tmp|var/tmp|dev|var/lib/private|var/cache/private|var/log/private)(/|$)"

// The workloads that must outlive an eviction (PRONTO-2061): the kubelet evicts the lowest priority first, and a pod with no
// priority class goes before a system one. host.nu only checks (a class is set by the workload's own manifest, in the repository that
// deploys it) and reports a workload that is gone, or runs under no system-*-critical class, as drift. Few on purpose: a node whose
// every pod is critical has none to evict first, which weakens eviction itself.
#Critical: {
	kubectl: *"k3s kubectl" | "kubectl"
	workloads!: list.MaxItems(8) & [#Workload, ...#Workload]
}

// The Dapr control plane in dapr-system (PRONTO-3569, dapr.nu): the chart's own objects (dapr/<version>.cue, a vendored rendering) with
// the sizes said here. On a single node a second replica buys no availability (the node is the one point of failure) and costs a
// leader election's lease writes, so HA is off by default: one replica of the operator, sentry, the injector and placement. The
// scheduler stays at 3: the chart renders it at 3 whatever `global.ha.enabled` says (it has no HA setting of its own), and its etcd
// keeps its members' data on their volumes, so a change is its own design, not a default.
#Dapr: {
	// The version the node runs: the engine's #Operators.dapr, and the vendored file dapr.nu renders (tests/unit/dapr.cue holds them equal).
	version: "1.16.21"
	ha:      *false | bool
	// How dapr.nu runs kubectl as root on the node: one of the supported launchers, mapped to a fixed command (as #DaprHeal's).
	kubectl: *"k3s kubectl" | "kubectl"
	replicas: {
		operator: *1 | (int & >=1 & <=3)
		sentry:   *1 | (int & >=1 & <=3)
		injector: *1 | (int & >=1 & <=3)
		// A raft group: an odd count, or a lost member stops the quorum.
		placement: *1 | 3
		if ha {
			operator:  3
			sentry:    3
			injector:  3
			placement: 3
		}
	}
	scheduler: 3
}

#Workload: {
	namespace!: =~"^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" & !~"^studio-"
	kind:       *"Deployment" | "StatefulSet" | "DaemonSet"
	name!:      =~"^[a-z0-9]([-a-z0-9.]*[a-z0-9])?$"
}

// The registries the node's k3s pulls images from (PRONTO-896, registries.nu): written to /etc/rancher/k3s/registries.yaml, the file
// k3s reads once, at its start. `mirrors` name where a registry's images come from, `configs` how to sign in to or trust one.
// There is no password field at all: `passwordFile` names a file on the node, mode 0600 and root's, whose one line is the password
// (a service account's JSON key, for Artifact Registry), so no secret is in CUE, in a generated host.json or on the Mac;
// registries.nu puts it in the live file on the node, and `extract` moves a key that is inline in the file into
// its own. A registry is named as k3s reads it: a host, with its port when it has one, or a `*` wildcard.
#Registries: {
	mirrors?: #RegistryMirrors
	configs?: #RegistryConfigs
	// Nothing to write is not a file: a node that keeps its own says no registries.
	struct.MinFields(1)

	// An address that is plain http, signed in to, is sent the credentials in the clear: only a loopback one (the node's own
	// registry) may be. k3s sends a config's credentials to the endpoints of the host the config is keyed by.
	// k3s reads registry-1.docker.io as docker.io, so a plain-http endpoint named that way is docker.io's (and the alias is no config key).
	_plain: [if mirrors != _|_ for _, m in mirrors for e in m.endpoint if strings.HasPrefix(e, "http://") {
		let h = strings.Split(e, "/")[2]
		if h == "registry-1.docker.io" {"docker.io"}
		if h != "registry-1.docker.io" {h}
	}]
	_authed: [if configs != _|_ for h, c in configs if c.auth != _|_ {h}]
	_cleartext: [for h in _plain if list.Contains(_authed, h) && !(h =~ "^(127\\.[0-9.]+|localhost)(:[0-9]+)?$") {h}]
	_cleartext: list.MaxItems(0)
}

#RegistryMirrors: struct.MinFields(1) & {[#RegistryHost]: {
	// Where this registry's images are looked up first, in order: plain http(s) addresses, no credentials in them.
	endpoint!: [#RegistryEndpoint, ...#RegistryEndpoint]
}}

#RegistryConfigs: struct.MinFields(1) & {[#RegistryHost]: {
	auth?: {
		username!:     #RegistryUser
		passwordFile!: #SecretFile
	}
	// Verification switched off is never beside credentials: they would go to whoever answers.
	tls?: {
		insecureSkipVerify!: bool
		if auth != _|_ {insecureSkipVerify: false}
	}
	struct.MinFields(1)
}}

// A registry as k3s reads it: one `*` (the default for all), or a DNS name or IPv4 address with an optional port that exists (1 to 65535).
// No `*.suffix` (k3s matches a wildcard as the whole name), no second colon, and not `registry-1.docker.io`: k3s reads it as docker.io, so a
// rule on one name would not hold for the other.
#RegistryHost: "*" | (=~"^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:\(_port))?$" & !~"^registry-1\\.docker\\.io(:|$)")

// 1 to 65535.
_port: "([1-9][0-9]{0,3}|[1-5][0-9]{4}|6[0-4][0-9]{3}|65[0-4][0-9]{2}|655[0-2][0-9]|6553[0-5])"

// No userinfo, quote, space or backslash: it is written inside double quotes in a YAML flow list.
#RegistryEndpoint: =~"^https?://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:\(_port))?(/[A-Za-z0-9._/-]*)?$"

// Written plain, as k3s reads it: `_svc_user`, `robot$ci` or `org+bot`. It starts with a
// letter or `_`, holds no `@` (which the template's placeholders hold), quote, space or backslash, and is not a word YAML reads as
// a boolean or null when written plain.
#RegistryUser: =~"^[A-Za-z_][A-Za-z0-9_.$+-]*$" & !~"(?i)^(true|false|yes|no|on|off|null|y|n)$"

// A file under /etc/pronto, read as root by the apply: no `..` or `//` (the folder it is in must also be root's and not writable by the group
// or others: the apply checks that on the node, where the modes are).
#SecretFile: =~"^/etc/pronto/[A-Za-z0-9._/-]+$" & !~"//" & !~"(^|/)\\.{1,2}(/|$)" & !~"/$"
