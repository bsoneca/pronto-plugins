// The software factory's static configuration (factory/README.md, docs/designs/software-factory-build.md).
// Written once here and emitted to factory/config.json (`cue export ./factory -e config --out json > factory/config.json`;
// the `factory` unit suite holds the committed file equal to this one).
//
// This repository is public: `caps` here are the factory's list-price spend caps (no secrets). The owner may override them in
// `~/.config/pronto/factory.cue`, unified with this file at run time (`pronto-factory run` exits 3
// when that file is absent).
package factory

import "list"

#PositiveNum: number & >0
#PositiveInt: int & >0
#Fraction:    number & >0 & <1

// Lowercase DNS hostname only (no scheme, port, IP literal, or GitHub host: repos enter as git bundles).
#EgressHost: string & =~"^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$" & !~"^[0-9.]+$" & !~"(^|\\.)github\\.com$" & !~"(^|\\.)githubusercontent\\.com$"

// Defaults are the caps set on 2026-12-08, list price: $10 per attempt, $20 per issue, $50 per week. They are defaults, not
// concrete values, so `~/.config/pronto/factory.cue` can override them when unified.
#Caps: {
	attempt: *10 | #PositiveNum
	review:  *1 | #PositiveNum
	issue:   *20 | #PositiveNum
	week:    *50 | #PositiveNum
	_issueGeAttempt: (issue >= attempt) & true
	_weekGeIssue:    (week >= issue) & true
}

#VmProfile: {
	profile:        string & =~"^[a-z0-9][a-z0-9-]*$"
	vmType:         *"vz" | "qemu" | "krunkit"
	arch:           *"aarch64" | "x86_64"
	cpu:            #PositiveInt
	memoryGiB:      #PositiveInt
	disk:           #PositiveInt
	runtime:        *"docker" | "containerd"
	gvisorRuntime:  *"runsc" | string
	gvisorPath:     *"/usr/bin/runsc" | string
	gvisorPlatform: *"systrap" | "ptrace" | "kvm"
	mountDir:       *"empty-mount" | string
}

#JobConfig: {
	cpu:                  #PositiveInt
	memoryGiB:            #PositiveInt
	pids:                 #PositiveInt
	timeoutMin:           #PositiveInt
	maxImplementAttempts: *3 | #PositiveInt
	maxFixAttempts:       *3 | #PositiveInt
	// A ceiling on attempts that never started Claude (they do not count toward the two limits above): a factory fault that keeps failing before Claude runs stops here.
	maxUnstartedAttempts: *10 | #PositiveInt
	containerRuntime:     *"runsc" | "runc"
	image:                *"factory-job:local" | string
	gatewayImage:         *"factory-gateway:local" | string
	workdir:              *"/work/repo" | string
	claudeConfigDir:      *"/work/claude" | string
	gatewayPort:          *3128 | (int & >=1024 & <=65535)
	gatewaySubnet:        *"172.30.0.0/24" | string
	gatewayIp:            *"172.30.0.2" | string
}

#AdmitConfig: {
	freeMemMin: #Fraction
	swapMaxGB:  #PositiveNum
}

#EvictConfig: {
	freeMemBelow: #Fraction
	swapAboveGB:  #PositiveNum
	forSeconds:   #PositiveInt
}

#Config: {
	caps: #Caps
	vm: {
		factory: #VmProfile
		...
	}
	job:        #JobConfig
	admit:      #AdmitConfig
	evict:      #EvictConfig
	egress:     [#EgressHost, ...#EgressHost]
	slotWeight: #PositiveInt

	// Cross-field invariants: job fits inside factory VM; eviction is stricter than admission.
	_jobFitsCpu:    (job.cpu <= vm.factory.cpu) & true
	_jobFitsMem:    (job.memoryGiB < vm.factory.memoryGiB) & true
	_evictBelowMem: (evict.freeMemBelow < admit.freeMemMin) & true
	_evictAboveSwp: (evict.swapAboveGB > admit.swapMaxGB) & true
	_egressUnique:  list.UniqueItems(egress) & true
}

config: #Config & {
	caps: {}
	vm: factory: {
		profile:   "factory"
		cpu:       4
		memoryGiB: 12
		disk:      60
	}
	job: {
		cpu:        2
		memoryGiB:  8
		pids:       2048
		// Owner's decision of 2026-12-13: 24 h (86400 s), kept until real runs are measured; the $10 per-attempt cap stays and a hung step holds a worker (PRONTO-3787).
		timeoutMin: 1440
	}
	admit: {
		freeMemMin: 0.35
		swapMaxGB:  4
	}
	evict: {
		freeMemBelow: 0.15
		swapAboveGB:  8
		forSeconds:   60
	}
	// Port 443 only; no GitHub host (repos enter as git bundles).
	// Every mise tool and browser is baked into the image, so jobs fetch nothing outside this list.
	egress: [
		"api.anthropic.com",
		"registry.npmjs.org",
		"jsr.io",
		"deno.land",
		"dl.deno.land",
		"proxy.golang.org",
		"sum.golang.org",
		"registry.cue.works",
	]
	slotWeight: 2
}
