package infra

import (
	"list"
	"strings"
)

_plan: #Plan & {
	backend: {bucket: "my-org-infra-tfstate", project: "example-project-123"}
	state: projects: {
		"example-project-123": {
			billing: "billingAccounts/AAAAAA-BBBBBB-CCCCCC"
			apis: "run.googleapis.com": true
			iam: "roles/viewer": {"user:b@example.com": true, "user:a@example.com": true}
			adopt: iam: ["roles/viewer"]
			serviceAccounts: "my-app-run": displayName: "my-app"
			buckets: "my-app-assets": {
				location:         "us-central1"
				uniformAccess:    true
				publicPrevention: "enforced"
				deleteAfterDays:  7
			}
			adopt: buckets: ["my-app-assets"]
		}
		"example-project-456": {
			create:  true
			billing: "billingAccounts/AAAAAA-BBBBBB-CCCCCC"
			apis: "run.googleapis.com": true
			secrets: "my-app-token": {
				source: "put by the operator"
				accessors: "user:a@example.com": true
				file: "config/token.txt"
			}
		}
	}
}
_tofu: _plan.tofu

// The schema holds what the live API would refuse.
badProjectID: "Example_Project" & matchN(0, [#ProjectID])
shortProjectID: "abc" & matchN(0, [#ProjectID])
goodProjectID: "example-project-123" & #ProjectID
badBilling: "012345" & matchN(0, [#Billing])
badMember: "someone@example.com" & matchN(0, [#Member])
ownerMember: "projectOwner:example-project-123" & #Member
bareOwnerMember: "projectOwner" & matchN(0, [#Member])
badBucket: "A" & matchN(0, [#BucketName])
badApi: "run" & matchN(0, [=~"^[a-z0-9-]+\\.googleapis\\.com$"])

// Defaults: the display name is the id, nothing is adopted, a made project is adopted whole.
defaultName:           _plan.state.projects["example-project-123"].name & "example-project-123"
defaultAdopt:          _plan.state.projects["example-project-123"].adoptAll & false
createAdopts:          _plan.state.projects["example-project-456"].adoptAll & true
accountEmail:          _plan.state.projects["example-project-123"].serviceAccounts["my-app-run"].email & "my-app-run@example-project-123.iam.gserviceaccount.com"
defaultBackendPrefix:  _plan.backend.prefix & "infra"
defaultBackendCreates: _plan.backend.existing & false
existingBackend: (#Backend & {bucket: "my-org-infra-tfstate", project: "example-project-123", existing: true}).existing & true
existingIsBool: "yes" & matchN(0, [#Backend.existing])

// A bucket anyone may read must say why; one nobody reads needs no reason.
publicNeedsWhy: matchN(0, [#Bucket & {
	location:         "us-central1"
	uniformAccess:    true
	publicPrevention: "inherited"
	iam: "roles/storage.objectViewer": allUsers: true
}]) & true
publicWithWhy: (#Bucket & {
	location:         "us-central1"
	uniformAccess:    true
	publicPrevention: "inherited"
	iam: "roles/storage.objectViewer": allUsers: true
	public: "a static site"
}).public & "a static site"

// The export: the backend, the provider, and only what each project adopts.
backendBucket: _tofu.terraform.backend.gcs.bucket & "my-org-infra-tfstate"
backendPrefix: _tofu.terraform.backend.gcs.prefix & "infra"
providerPin:   _tofu.terraform.required_providers.google.version & "~> 7.0"
onlyAdopted: [for k, _ in _tofu.resource.google_project_service {k}] & ["example_project_456_run_googleapis_com"]
adoptedRole: _tofu.resource.google_project_iam_binding.example_project_123_roles_viewer.role & "roles/viewer"
membersSorted: _tofu.resource.google_project_iam_binding.example_project_123_roles_viewer.members & ["user:a@example.com", "user:b@example.com"]
notAdopted: [for k, _ in _tofu.resource if k == "google_service_account" {k}] & []
bucketLifecycle: _tofu.resource.google_storage_bucket.my_app_assets.lifecycle_rule & [{action: type: "Delete", condition: age: 7}]
// PRONTO-2330: soft delete and the noncurrent-only rule, beside deleteAfterDays (whose rule is untouched), and the ranges they hold to.
_softBucket: {location: "us-central1", uniformAccess: true, publicPrevention: "enforced"}
_softPlan: #Plan & {
	backend: {bucket: "my-org-infra-tfstate", project: "example-project-123"}
	state: projects: "example-project-123": {
		billing: "billingAccounts/AAAAAA-BBBBBB-CCCCCC"
		apis: "run.googleapis.com": true
		buckets: {
			"soft-only": _softBucket & {softDeleteDays: 30}
			"kept": _softBucket & {softDeleteDays: 30, keepNoncurrentDays: 90}
			"both-rules": _softBucket & {deleteAfterDays: 7, keepNoncurrentDays: 90}
			"plain": _softBucket
			"newest": _softBucket & {keepNewerVersions: 50}
		}
		adopt: buckets: ["soft-only", "kept", "both-rules", "plain", "newest"]
	}
}
_softTofu: _softPlan.tofu.resource.google_storage_bucket
softDeleteRendered: _softTofu.soft_only.soft_delete_policy & [{retention_duration_seconds: 2592000}]
softOnlyHasNoRule: (_softTofu.soft_only.lifecycle_rule == _|_) & true
noncurrentRuleOnly: _softTofu.kept.lifecycle_rule & [{action: type: "Delete", condition: {with_state: "ARCHIVED", days_since_noncurrent_time: 90}}]
noncurrentTurnsOnVersioning: _softTofu.kept.versioning.enabled & true
bothRules: _softTofu.both_rules.lifecycle_rule & [{action: type: "Delete", condition: age: 7}, {action: type: "Delete", condition: {with_state: "ARCHIVED", days_since_noncurrent_time: 90}}]
newestVersionsRule: _softTofu.newest.lifecycle_rule & [{action: type: "Delete", condition: {with_state: "ARCHIVED", num_newer_versions: 50}}]
newestTurnsOnVersioning: _softTofu.newest.versioning.enabled & true
newestNeedsACount: _ok & {buckets: "my-app-assets": _softBucket & {keepNewerVersions: 0}} & matchN(0, [#Project])
plainHasNeither: [_softTofu.plain.soft_delete_policy == _|_, _softTofu.plain.lifecycle_rule == _|_] & [true, true]
softDeleteTooShort: _ok & {buckets: "my-app-assets": _softBucket & {softDeleteDays: 6}} & matchN(0, [#Project])
softDeleteTooLong: _ok & {buckets: "my-app-assets": _softBucket & {softDeleteDays: 91}} & matchN(0, [#Project])
softDeleteEdges: _ok & {buckets: "my-app-assets": _softBucket & {softDeleteDays: 7}} & matchN(1, [#Project])
softDeleteUpperEdge: _ok & {buckets: "my-app-assets": _softBucket & {softDeleteDays: 90}} & matchN(1, [#Project])
noncurrentNeedsDays: _ok & {buckets: "my-app-assets": _softBucket & {keepNoncurrentDays: 0}} & matchN(0, [#Project])
noncurrentVersioningCannotBeOff: _ok & {buckets: "my-app-assets": _softBucket & {keepNoncurrentDays: 90, versioning: false}} & matchN(0, [#Project])
bucketNeverForceDestroyed: _tofu.resource.google_storage_bucket.my_app_assets.force_destroy & false

// A project this state makes: its project resource, its resources after it, and no import.
createdProject: _tofu.resource.google_project.example_project_456.deletion_policy & "PREVENT"
billingBare:    _tofu.resource.google_project.example_project_456.billing_account & "AAAAAA-BBBBBB-CCCCCC"
createdAfterProject: _tofu.resource.google_project_service.example_project_456_run_googleapis_com.depends_on & ["google_project.example_project_456"]
createdNotImported: [for i in _tofu.import if strings.Contains(i.id, "example-project-456") {i}] & []
foundImported: [for i in _tofu.import if i.to == "google_project_service.example_project_123_run_googleapis_com" {i.id}] & []

// A secret's file is read from beside the state folder, and its version rolls with the file.
secretFile: _tofu.resource.google_secret_manager_secret_version.example_project_456_my_app_token.secret_data & "$"+"{file(\"$"+"{path.module}/../config/token.txt\")}"

// The files the host writes: verbs, pins, the state to start from, a module for it.
_host: #Host & {module: "example.com/infra@v0", bucket: "my-org-infra-tfstate", project: "example-project-123"}
hostFiles: [for p, _ in _host.files {p}] & [".say.cue", ".mise.toml", ".gitignore", "cue.mod/module.cue", "state.cue"]
hostSeeded: [for p, f in _host.files if f.seed {p}] & ["cue.mod/module.cue", "state.cue"]
hostPins:           strings.Contains(_host.files[".mise.toml"].text, "opentofu = \"1.13.2\"") & true
hostVerbs:          strings.Contains(_host.files[".say.cue"].text, "verify: rulemap: infra:") & true
hostPlanReadsFresh: strings.Contains(_host.files[".say.cue"].text, "saved-plan make") & true
hostStateBucket:    strings.Contains(_host.files["state.cue"].text, "bucket: \"my-org-infra-tfstate\"") & true

// Validation on real state values, not only on the patterns: each bad project is refused whole.
_ok: {id: "example-project-123", billing: "billingAccounts/AAAAAA-BBBBBB-CCCCCC"}
okProject: _ok & matchN(1, [#Project])
bareMember: _ok & {iam: "roles/viewer": user: true} & matchN(0, [#Project])
badBucketKey: _ok & {buckets: A: {location: "us-central1", uniformAccess: true, publicPrevention: "enforced"}} & matchN(0, [#Project])
shortBilling: {id: "example-project-123", billing: "billingAccounts/A"} & matchN(0, [#Project])
bothIamAndMembers: _ok & {iam: "roles/viewer": "user:a@example.com": true, members: "roles/viewer": "user:b@example.com": true} & matchN(0, [#Project])
iamAndMembersApart: _ok & {iam: "roles/viewer": "user:a@example.com": true, members: "roles/editor": "user:b@example.com": true} & matchN(1, [#Project])
_bucket: {location: "us-central1", uniformAccess: true, publicPrevention: "inherited"}
publicAuthenticated: _ok & {buckets: "my-app-assets": _bucket & {iam: "roles/storage.objectViewer": allAuthenticatedUsers: true}} & matchN(0, [#Project])
publicAdmin: _ok & {buckets: "my-app-assets": _bucket & {iam: "roles/storage.objectAdmin": allUsers: true}} & matchN(0, [#Project])
publicExplained: _ok & {buckets: "my-app-assets": _bucket & {iam: "roles/storage.objectAdmin": allUsers: true, public: "a static site"}} & matchN(1, [#Project])

// What the plugin did not create is not destroyed by a plan of this state, and what it removes
// from the state is held by the verbs (say.cue.txt).
accountKept:             _s.google_service_account.example_project_123_my_app_run.lifecycle.prevent_destroy & true
bucketKept:              _tofu.resource.google_storage_bucket.my_app_assets.lifecycle.prevent_destroy & true
secretKept:              _tofu.resource.google_secret_manager_secret.example_project_456_my_app_token.lifecycle.prevent_destroy & true
verbsRefuseDeletes:      strings.Contains(_host.files[".say.cue"].text, "--spare") & strings.Contains(_host.files[".say.cue"].text, "ABANDON") & true
verbsRunTheFoldersCheck: strings.Contains(_host.files[".say.cue"].text, "--check") & strings.Contains(_host.files[".say.cue"].text, "infra-check") & strings.Contains(_host.files[".say.cue"].text, "INFRA_PLAN_CHANGES") & true
verbsKeepOtherPlans:     strings.Contains(_host.files[".say.cue"].text, "rm -f tofu/infra.tfplan") & false

// A grant that is new is made, not imported; one that is there is imported.
_new: #Plan & {
	backend: _plan.backend
	state: projects: "example-project-123": {
		billing:  "billingAccounts/AAAAAA-BBBBBB-CCCCCC"
		adoptAll: true
		members: {"roles/viewer": "user:a@example.com": true, "roles/editor": "user:b@example.com": true}
		fresh: members: ["roles/editor"]
	}
}
freshNotImported: [for i in _new.tofu.import if strings.Contains(i.id, "roles/editor") {i}] & []
existingImported: [for i in _new.tofu.import if strings.Contains(i.id, "roles/viewer") {i.id}] & ["example-project-123 roles/viewer user:a@example.com"]

// A new service waits for its account, its secrets and the services it needs; its account's grants
// name the account by reference.
_svc: #Plan & {
	backend: _plan.backend
	state: projects: "example-project-123": {
		billing:  "billingAccounts/AAAAAA-BBBBBB-CCCCCC"
		adoptAll: true
		apis: "run.googleapis.com": true
		serviceAccounts: "my-app-run": {displayName: "my-app", iam: "roles/iam.serviceAccountUser": "user:a@example.com": true}
		secrets: {
			"my-app-token": {source: "operator", accessors: "user:a@example.com": true, file: "config/token.txt"}
			"other": {source: "operator", accessors: "user:a@example.com": true}
		}
		runServices: "my-app": {
			location:       "us-central1"
			image:          "us-docker.pkg.dev/example-project-123/pronto/my-app:1"
			port:           8080
			serviceAccount: "my-app-run@example-project-123.iam.gserviceaccount.com"
			cpu:            "1"
			memory:         "512Mi"
			timeout:        "300s"
			maxInstances:   2
			secretEnv: {TOKEN: "my-app-token", OTHER: "other"}
			invokers: "user:a@example.com": true
		}
	}
}
_s: _svc.tofu.resource
serviceWaits: _s.google_cloud_run_v2_service.example_project_123_my_app.depends_on & [
	"google_project_service.example_project_123_run_googleapis_com",
	"google_service_account.example_project_123_my_app_run",
	"google_secret_manager_secret.example_project_123_my_app_token",
	"google_secret_manager_secret.example_project_123_other",
	"google_secret_manager_secret_iam_binding.example_project_123_my_app_token",
	"google_secret_manager_secret_iam_binding.example_project_123_other",
	"google_secret_manager_secret_version.example_project_123_my_app_token",
]
accountGrantByReference: _s.google_service_account_iam_binding.example_project_123_my_app_run_roles_iam_serviceAccountUser.service_account_id & "${google_service_account.example_project_123_my_app_run.name}"
managedEnvVersion:       _s.google_cloud_run_v2_service.example_project_123_my_app.template.containers[0].env[1].value_source.secret_key_ref.version & "${google_secret_manager_secret_version.example_project_123_my_app_token.version}"
unmanagedEnvLatest:      _s.google_cloud_run_v2_service.example_project_123_my_app.template.containers[0].env[0].value_source.secret_key_ref.version & "latest"
rotationKeepsOld: _s.google_secret_manager_secret_version.example_project_123_my_app_token & {deletion_policy: "ABANDON", lifecycle: create_before_destroy: true}

// A secret described with a file but not adopted is not referenced: its reader takes the latest.
_draft: #Plan & {
	backend: _plan.backend
	state: projects: "example-project-123": {
		billing: "billingAccounts/AAAAAA-BBBBBB-CCCCCC"
		adopt: runServices: ["my-app"]
		secrets: "my-app-token": {source: "operator", accessors: "user:a@example.com": true, file: "config/token.txt"}
		runServices: "my-app": _svc.state.projects["example-project-123"].runServices["my-app"]
	}
}
draftReadsLatest: _draft.tofu.resource.google_cloud_run_v2_service.example_project_123_my_app.template.containers[0].env[0].value_source.secret_key_ref.version & "latest"
draftNoVersion: [for k, _ in _draft.tofu.resource if k == "google_secret_manager_secret_version" {k}] & []

// The verbs: a plan is made, read and kept by plan.nu (its own tests are plan_test.nu), only as
// tofu/plan-<sha256>.tfplan; the whole state is vetted before it is exported; release applies the
// plan whose digest INFRA_PLAN_SHA256 names.
_verbs:               _host.files[".say.cue"].text
_verify:              strings.Split(strings.Split(_verbs, "verify: rulemap: infra")[1], "release: rulemap: infra")[0]
_release:             strings.Split(_verbs, "release: rulemap: infra")[1]
verifyMakesSavedPlan: strings.Contains(_verify, "saved-plan make") & true
vetsBeforeExport:     strings.Index(_verify, "cue vet -c .") < strings.Index(_verify, "\\(_export)") & true
exportsThePlan:       strings.Contains(_verbs, "cue export . -e plan.tofu --out json | complete") & true
noSaveOfExport:       strings.Contains(_verbs, "| save -f tofu/main.tf.json") & false
releaseAppliesDigest: strings.Contains(_release, "saved-plan apply ($env.INFRA_PLAN_SHA256? | default '')") & true

// fresh marks a binding on its own, so a parent that exists can be given a new binding; and it
// has no entry for a kind it cannot honour.
_binding: #Plan & {
	backend: _plan.backend
	state: projects: "example-project-123": {
		billing:  "billingAccounts/AAAAAA-BBBBBB-CCCCCC"
		adoptAll: true
		serviceAccounts: "my-app-run": {displayName: "my-app", iam: "roles/iam.serviceAccountUser": "user:a@example.com": true}
		repositories: pronto: {location: "us-central1", format: "DOCKER", iam: "roles/artifactregistry.reader": "user:a@example.com": true}
		buckets: "my-app-assets": {location: "us-central1", uniformAccess: true, publicPrevention: "enforced", iam: "roles/storage.objectAdmin": "user:a@example.com": true}
		runServices: "my-app": {
			location:       "us-central1"
			image:          "us-docker.pkg.dev/example-project-123/pronto/my-app:1"
			port:           8080
			serviceAccount: "my-app-run@example-project-123.iam.gserviceaccount.com"
			cpu:            "1"
			memory:         "512Mi"
			timeout:        "300s"
			maxInstances:   2
			invokers: "user:a@example.com": true
		}
		fresh: {
			serviceAccountIam: ["my-app-run/roles/iam.serviceAccountUser"]
			repositoryIam: ["pronto/roles/artifactregistry.reader"]
			bucketIam: ["my-app-assets/roles/storage.objectAdmin"]
			runServiceIam: ["my-app"]
		}
	}
}
_ims: [for i in _binding.tofu.import {i.to}]
parentsStillImported: [for a in _ims if a == "google_service_account.example_project_123_my_app_run" || a == "google_artifact_registry_repository.example_project_123_pronto" || a == "google_storage_bucket.my_app_assets" || a == "google_cloud_run_v2_service.example_project_123_my_app" {a}] & [
	"google_service_account.example_project_123_my_app_run",
	"google_storage_bucket.my_app_assets",
	"google_cloud_run_v2_service.example_project_123_my_app",
	"google_artifact_registry_repository.example_project_123_pronto",
]
bindingsNotImported: [for a in _ims if strings.Contains(a, "_iam_binding") {a}] & []
freshBucketsRefused: _ok & {fresh: buckets: ["my-app-assets"]} & matchN(0, [#Project])
freshSecretsRefused: _ok & {fresh: secrets: ["my-app-token"]} & matchN(0, [#Project])

// Ordering: a project grant waits for the accounts made beside it; a repository's grant for the
// repository; a service for its secrets' grants (above).
_order: #Plan & {
	backend: _plan.backend
	state: projects: "example-project-123": {
		billing:  "billingAccounts/AAAAAA-BBBBBB-CCCCCC"
		adoptAll: true
		iam: "roles/viewer": "serviceAccount:my-app-run@example-project-123.iam.gserviceaccount.com": true
		serviceAccounts: "my-app-run": displayName:                                                   "my-app"
		repositories: pronto: {location: "us-central1", format: "DOCKER", iam: "roles/artifactregistry.reader": "user:a@example.com": true}
	}
}
projectGrantWaitsForAccount: _order.tofu.resource.google_project_iam_binding.example_project_123_roles_viewer.depends_on & ["google_service_account.example_project_123_my_app_run"]
repositoryGrantWaitsForRepository: _order.tofu.resource.google_artifact_registry_repository_iam_binding.example_project_123_pronto_roles_artifactregistry_reader.depends_on & ["google_artifact_registry_repository.example_project_123_pronto"]

// A grant that names an account this state keeps waits for it, whatever it is a grant on.
_acct: "serviceAccount:my-app-run@example-project-123.iam.gserviceaccount.com"
_named: #Plan & {
	backend: _plan.backend
	state: projects: "example-project-123": {
		billing:  "billingAccounts/AAAAAA-BBBBBB-CCCCCC"
		adoptAll: true
		serviceAccounts: {
			"my-app-run": displayName: "my-app"
			"other-account": {displayName: "other", iam: "roles/iam.serviceAccountUser": (_acct): true}
		}
		repositories: pronto: {location: "us-central1", format: "DOCKER", iam: "roles/artifactregistry.reader": (_acct): true}
		buckets: "my-app-assets": {location: "us-central1", uniformAccess: true, publicPrevention: "enforced", iam: "roles/storage.objectAdmin": (_acct): true}
		secrets: "my-app-token": {source: "operator", accessors: (_acct): true, adders: (_acct): true}
		runServices: "my-app": {
			location:       "us-central1"
			image:          "us-docker.pkg.dev/example-project-123/pronto/my-app:1"
			port:           8080
			serviceAccount: "my-app-run@example-project-123.iam.gserviceaccount.com"
			cpu:            "1"
			memory:         "512Mi"
			timeout:        "300s"
			maxInstances:   2
			invokers: (_acct): true
		}
	}
}
_n: _named.tofu.resource
_waitsAccount: ["google_service_account.example_project_123_my_app_run"]
accountGrantWaits: _n.google_service_account_iam_binding.example_project_123_other_account_roles_iam_serviceAccountUser.depends_on & _waitsAccount
repositoryGrantWaitsForAccount: _n.google_artifact_registry_repository_iam_binding.example_project_123_pronto_roles_artifactregistry_reader.depends_on & ["google_artifact_registry_repository.example_project_123_pronto", "google_service_account.example_project_123_my_app_run"]
bucketGrantWaitsForAccount:  _n.google_storage_bucket_iam_binding.my_app_assets_roles_storage_objectAdmin.depends_on & _waitsAccount
secretGrantWaitsForAccount:  _n.google_secret_manager_secret_iam_binding.example_project_123_my_app_token.depends_on & _waitsAccount
secretAddersWaitForAccount:  _n.google_secret_manager_secret_iam_binding.example_project_123_my_app_token_adders.depends_on & _waitsAccount
invokerGrantWaitsForAccount: _n.google_cloud_run_v2_service_iam_binding.example_project_123_my_app.depends_on & _waitsAccount

// Every plan file the verbs write is ignored.
ignoresTempFiles: strings.Contains(_host.files[".gitignore"].text, "*.pronto-tmp") & true
ignoresPlans:     strings.Contains(_host.files[".gitignore"].text, "tofu/*.tfplan*") & true

// An account made in one project is waited for by a grant in another.
_two: #Plan & {
	backend: _plan.backend
	state: projects: {
		"example-project-123": {
			billing:  "billingAccounts/AAAAAA-BBBBBB-CCCCCC"
			adoptAll: true
			serviceAccounts: "my-app-run": displayName: "my-app"
		}
		"example-project-456": {
			billing:  "billingAccounts/AAAAAA-BBBBBB-CCCCCC"
			adoptAll: true
			repositories: pronto: {location: "us-central1", format: "DOCKER", iam: "roles/artifactregistry.reader": (_acct): true}
			iam: "roles/viewer": (_acct):     true
			members: "roles/editor": (_acct): true
		}
	}
}
_x: _two.tofu.resource
crossRepositoryGrantWaits: _x.google_artifact_registry_repository_iam_binding.example_project_456_pronto_roles_artifactregistry_reader.depends_on & ["google_artifact_registry_repository.example_project_456_pronto", "google_service_account.example_project_123_my_app_run"]
crossProjectGrantWaits: _x.google_project_iam_binding.example_project_456_roles_viewer.depends_on & _waitsAccount
crossProjectMemberWaits: [for k, r in _x.google_project_iam_member if r.role == "roles/editor" {r.depends_on}] & [_waitsAccount]

// Firebase and Identity Platform, and a budget: each through the alias that bills its project,
// imported by Google's id, and kept from deletion; Hosting needs the beta provider.
_fire: #Plan & {
	backend: _plan.backend
	state: projects: "example-project-123": {
		billing: "billingAccounts/AAAAAA-BBBBBB-CCCCCC"
		apiKeys: "0a1b2c3d-0000-4000-8000-000000000001": {
			displayName: "Browser key"
			services: ["identitytoolkit.googleapis.com", "securetoken.googleapis.com"]
			referrers: ["https://my-app.web.app/*"]
		}
		identityPlatform: {
			phone: true
			smsRegions: ["BR"]
			authorizedDomains: ["my-app.web.app", "example.com"]
			blockingFunctions: beforeSendSms: "https://my-app-abc-uc.a.run.app"
		}
		budgets: sms: {
			id:          "7b32846b-0000-4000-8000-000000000002"
			displayName: "SMS"
			amount: {units: 200, currency: "BRL"}
			projects: ["projects/123456789"]
			services: ["services/DC5D-D207-FD2F"]
			current: [0.5, 1.0]
			forecasted: [1.0]
		}
		hostingSites: "my-app": {}
		adopt: {
			apiKeys: ["0a1b2c3d-0000-4000-8000-000000000001"]
			identityPlatform: ["config"]
			budgets: ["sms"]
			hostingSites: ["my-app"]
		}
	}
}
_f: _fire.tofu.resource
_fi: {for i in _fire.tofu.import {(i.to): i.id}}
quotaAlias: [for c in _fire.tofu.provider.google if c.alias != _|_ {c}] & [{alias: "example_project_123", billing_project: "example-project-123", user_project_override: true}]
betaOnlyForHosting: _fire.tofu.terraform.required_providers["google-beta"].source & "hashicorp/google-beta"
noBetaWithoutHosting: [for k, _ in _plan.tofu.terraform.required_providers {k}] & ["google"]
keyBilled: _f.google_apikeys_key.example_project_123_0a1b2c3d_0000_4000_8000_000000000001.provider & "google.example_project_123"
keyRestricted: _f.google_apikeys_key.example_project_123_0a1b2c3d_0000_4000_8000_000000000001.restrictions & {api_targets: [{service: "identitytoolkit.googleapis.com"}, {service: "securetoken.googleapis.com"}], browser_key_restrictions: allowed_referrers: ["https://my-app.web.app/*"]}
keyImported: _fi["google_apikeys_key.example_project_123_0a1b2c3d_0000_4000_8000_000000000001"] & "projects/example-project-123/locations/global/keys/0a1b2c3d-0000-4000-8000-000000000001"
keyKept:     _f.google_apikeys_key.example_project_123_0a1b2c3d_0000_4000_8000_000000000001.lifecycle.prevent_destroy & true
smsOnlyTo: _f.google_identity_platform_config.example_project_123.sms_region_config.allowlist_only.allowed_regions & ["BR"]
smsHook: _f.google_identity_platform_config.example_project_123.blocking_functions.triggers & [{event_type: "beforeSendSms", function_uri: "https://my-app-abc-uc.a.run.app"}]
domainsInOrder: _f.google_identity_platform_config.example_project_123.authorized_domains & ["my-app.web.app", "example.com"]
configImported:  _fi["google_identity_platform_config.example_project_123"] & "projects/example-project-123/config"
budgetOnAccount: _f.google_billing_budget.example_project_123_sms.billing_account & "AAAAAA-BBBBBB-CCCCCC"
budgetAmount: _f.google_billing_budget.example_project_123_sms.amount.specified_amount & {currency_code: "BRL", units: "200"}
budgetThresholds: _f.google_billing_budget.example_project_123_sms.threshold_rules & [{threshold_percent: 0.5, spend_basis: "CURRENT_SPEND"}, {threshold_percent: 1.0, spend_basis: "CURRENT_SPEND"}, {threshold_percent: 1.0, spend_basis: "FORECASTED_SPEND"}]
budgetImported: _fi["google_billing_budget.example_project_123_sms"] & "billingAccounts/AAAAAA-BBBBBB-CCCCCC/budgets/7b32846b-0000-4000-8000-000000000002"
siteOnBeta:     _f.google_firebase_hosting_site.example_project_123_my_app.provider & "google-beta.example_project_123"
siteImported:   _fi["google_firebase_hosting_site.example_project_123_my_app"] & "projects/example-project-123/sites/my-app"
budgetNeedsId: _ok & {budgets: sms: {displayName: "SMS", amount: {units: 1, currency: "BRL"}}} & matchN(0, [#Project])
freshBudgetNoId: _ok & {budgets: sms: {displayName: "SMS", amount: {units: 1, currency: "BRL"}}, fresh: budgets: ["sms"]} & matchN(1, [#Project])

// In a project this state makes, what was found there is imported; the rest is still made.
_found: #Plan & {
	backend: _plan.backend
	state: projects: "example-project-456": {
		create:  true
		billing: "billingAccounts/AAAAAA-BBBBBB-CCCCCC"
		serviceAccounts: {"my-app-preview": displayName: "previews", "my-app-new": displayName: "new"}
		members: "roles/cloudsql.client": "serviceAccount:my-app-preview@example-project-456.iam.gserviceaccount.com": true
		found: {serviceAccounts: ["my-app-preview"], members: ["roles/cloudsql.client/serviceAccount:my-app-preview@example-project-456.iam.gserviceaccount.com"]}
	}
}
foundOnly: [for i in _found.tofu.import {i.id}] & [
	"projects/example-project-456/serviceAccounts/my-app-preview@example-project-456.iam.gserviceaccount.com",
	"example-project-456 roles/cloudsql.client serviceAccount:my-app-preview@example-project-456.iam.gserviceaccount.com",
]

// Identity Platform's providers and its hook's tokens are written off as well as on, as Google
// reads them back, so an import of a config that has them off changes nothing.
hookGetsNoTokens: _f.google_identity_platform_config.example_project_123.blocking_functions.forward_inbound_credentials & {access_token: false, id_token: false, refresh_token: false}
emailOffWritten: _f.google_identity_platform_config.example_project_123.sign_in & {phone_number: enabled: true, email: {enabled: false, password_required: false}}

// In a made project, a grant found is imported by role and member: another member of the role is made.
_foundGrant: #Plan & {
	backend: _plan.backend
	state: projects: "example-project-456": {
		create:  true
		billing: "billingAccounts/AAAAAA-BBBBBB-CCCCCC"
		members: "roles/viewer": {"user:a@example.com": true, "user:b@example.com": true}
		found: members: ["roles/viewer/user:a@example.com"]
		budgets: sms: {id: "7b32846b-0000-4000-8000-000000000002", displayName: "SMS", amount: {units: 1, currency: "BRL"}}
	}
}
foundGrantOnly: [for i in _foundGrant.tofu.import {i.id}] & [
	"billingAccounts/AAAAAA-BBBBBB-CCCCCC/budgets/7b32846b-0000-4000-8000-000000000002",
	"example-project-456 roles/viewer user:a@example.com",
]
identityPlatformAdoptName: _ok & {adopt: identityPlatform: ["cfg"]} & matchN(0, [#Project])

// Monitoring: an email channel, the policies of a generated file sent to it, and a service with a
// container beside the one that serves (a dashboard and the proxy it queries).
_watch: #Plan & {
	backend: _plan.backend
	state: projects: "example-project-123": {
		billing:  "billingAccounts/AAAAAA-BBBBBB-CCCCCC"
		adoptAll: true
		apis: "monitoring.googleapis.com": true
		notificationChannels: oncall: email: "oncall@example.com"
		alertPolicies: "my-app-journeys": {file: "config/alerts.json", channels: ["oncall"]}
		runServices: dashboards: _svc.state.projects["example-project-123"].runServices["my-app"] & {
			secretEnv: {}
			sidecars: proxy: {image: "registry.example.com/proxy:1", args: ["--listen=:9090"]}
		}
	}
}
_w: _watch.tofu.resource
channelEmail: _w.google_monitoring_notification_channel.example_project_123_oncall & {type: "email", labels: email_address: "oncall@example.com"}
_policies:        _w.google_monitoring_alert_policy.example_project_123_my_app_journeys
policiesFromFile: _policies.for_each & "$"+"{{for p in jsondecode(file(\"$"+"{path.module}/../config/alerts.json\")) : p.name => p}}"
policiesPromQL:   _policies.conditions[0].condition_prometheus_query_language.query & "$"+"{each.value.expr}"
policiesToChannel: _policies.notification_channels & ["$" + "{google_monitoring_notification_channel.example_project_123_oncall.id}"]
policiesAfterChannel: list.Contains(_policies.depends_on, "google_monitoring_notification_channel.example_project_123_oncall") & true
policiesNeverImported: [for i in _watch.tofu.import if strings.HasPrefix(i.to, "google_monitoring") {i}] & []
_containers: _w.google_cloud_run_v2_service.example_project_123_dashboards.template.containers
sidecarsNamed: [for c in _containers {c.name}] & ["dashboards", "proxy"]
sidecarNoPort: [for c in _containers if c.ports != _|_ {c.name}] & ["dashboards"]
loneContainerUnnamed: [for c in _s.google_cloud_run_v2_service.example_project_123_my_app.template.containers if c.name != _|_ {c}] & []
// A policy naming a channel the project lacks is refused.
unknownChannel: _ok & {alertPolicies: x: {file: "a.json", channels: ["nobody"]}} & matchN(0, [#Project])

// Inline policies (the state's own, no file) and outside uptime checks with their policy.
_uptime: #Plan & {
	backend: _plan.backend
	state: projects: "example-project-123": {
		billing:  "billingAccounts/AAAAAA-BBBBBB-CCCCCC"
		adoptAll: true
		apis: "monitoring.googleapis.com": true
		notificationChannels: oncall: email: "oncall@example.com"
		alertPolicies: heartbeat: {
			channels: ["oncall"]
			policies: silent: {
				displayName:   "Heartbeat silent"
				expr:          "absent_over_time(vector(1)[15m:])"
				duration:      "600s"
				severity:      "page"
				documentation: "The node sends no heartbeat."
				labels: {app: "node"}
			}
		}
		uptimeChecks: "example-com": {host: "example.com", path: "/healthz", channels: ["oncall"]}
	}
}
_u:      _uptime.tofu.resource
_inline: _u.google_monitoring_alert_policy.example_project_123_heartbeat_silent
inlineNoFile: [for k, _ in _inline if k == "for_each" {k}] & []
inlineQuery:    _inline.conditions[0].condition_prometheus_query_language.query & "absent_over_time(vector(1)[15m:])"
inlineSeverity: _inline.severity & "CRITICAL"
inlineInterval: _inline.conditions[0].condition_prometheus_query_language.evaluation_interval & "60s"
inlineToChannel: _inline.notification_channels & ["$" + "{google_monitoring_notification_channel.example_project_123_oncall.id}"]
_check: _u.google_monitoring_uptime_check_config.example_project_123_example_com
checkHttps: _check.http_check & {path: "/healthz", port: 443, use_ssl: true, validate_ssl: true}
checkIsTwoXX: _check.http_check.accepted_response_status_codes & [{status_class: "STATUS_CLASS_2XX"}]
checkEveryMinute: _check.period & "60s"
checkRegions:     list.MinItems(_check.selected_regions, 3) & true
checkHost: _check.monitored_resource.labels & {host: "example.com", project_id: "example-project-123"}
_uptimePolicy: _u.google_monitoring_alert_policy.example_project_123_example_com_uptime
uptimePolicyTwoRegions: _uptimePolicy.conditions[0].condition_threshold & {threshold_value: 1, duration: "300s", comparison: "COMPARISON_GT"}
uptimePolicyOnCheck: strings.Contains(_uptimePolicy.conditions[0].condition_threshold.filter, "google_monitoring_uptime_check_config.example_project_123_example_com.uptime_check_id") & true
uptimePolicyToChannel: _uptimePolicy.notification_channels & ["$" + "{google_monitoring_notification_channel.example_project_123_oncall.id}"]
uptimeNeverImported: [for i in _uptime.tofu.import if strings.HasPrefix(i.to, "google_monitoring") {i}] & []
// Fewer than three regions, and a channel the project lacks, are refused.
twoRegionsRefused: _ok & {notificationChannels: o: email: "a@b.co", uptimeChecks: x: {host: "a.co", channels: ["o"], regions: ["USA", "EUROPE"]}} & matchN(0, [#Project])
uptimeUnknownChannel: _ok & {uptimeChecks: x: {host: "a.co", channels: ["nobody"]}} & matchN(0, [#Project])
// A custom metric's descriptor is made, and every alert policy waits for it.
_metric: #Plan & {
	backend: _plan.backend
	state: projects: "example-project-123": {
		billing:  "billingAccounts/AAAAAA-BBBBBB-CCCCCC"
		adoptAll: true
		apis: "monitoring.googleapis.com": true
		notificationChannels: oncall: email: "oncall@example.com"
		metricDescriptors: "custom.googleapis.com/my/failing_streak": {
			displayName: "Failing streak"
			description: "Runs in a row that failed"
			labels: {host: {}, app: {description: "the app"}}
		}
		alertPolicies: "my-app-journeys": {file: "config/alerts.json", channels: ["oncall"]}
		alertPolicies: heartbeat: {
			channels: ["oncall"]
			policies: silent: {displayName: "S", expr: "vector(1)", duration: "60s", documentation: "d", labels: {}}
		}
	}
}
_m:          _metric.tofu.resource
_descriptor: _m.google_monitoring_metric_descriptor.example_project_123_custom_googleapis_com_my_failing_streak
descriptorShape: _descriptor & {project: "example-project-123", type: "custom.googleapis.com/my/failing_streak", metric_kind: "GAUGE", value_type: "INT64", unit: "1"}
descriptorLabels: _descriptor.labels & [{key: "app", value_type: "STRING", description: "the app"}, {key: "host", value_type: "STRING", description: ""}]
descriptorAfterApi:          list.Contains(_descriptor.depends_on, "google_project_service.example_project_123_monitoring_googleapis_com") & true
_dep:                        "google_monitoring_metric_descriptor.example_project_123_custom_googleapis_com_my_failing_streak"
filePolicyAfterDescriptor:   list.Contains(_m.google_monitoring_alert_policy.example_project_123_my_app_journeys.depends_on, _dep) & true
inlinePolicyAfterDescriptor: list.Contains(_m.google_monitoring_alert_policy.example_project_123_heartbeat_silent.depends_on, _dep) & true
descriptorNeverImported: [for i in _metric.tofu.import if strings.HasPrefix(i.to, "google_monitoring_metric") {i}] & []
// Only a custom metric, by a well-formed type, with a numeric or boolean value, a legal label key and a gauge if boolean, is accepted.
_md: {displayName: "x", description: "x"}
emptySegmentRefused: _ok & {metricDescriptors: "custom.googleapis.com/a//b": _md} & matchN(0, [#Project])
trailingSlashRefused: _ok & {metricDescriptors: "custom.googleapis.com/a/": _md} & matchN(0, [#Project])
stringValueRefused: _ok & {metricDescriptors: "custom.googleapis.com/a": _md & {valueType: "STRING"}} & matchN(0, [#Project])
badLabelKeyRefused: _ok & {metricDescriptors: "custom.googleapis.com/a": _md & {labels: "Bad-Key": {}}} & matchN(0, [#Project])
boolCumulativeRefused: _ok & {metricDescriptors: "custom.googleapis.com/a": _md & {valueType: "BOOL", kind: "CUMULATIVE"}} & matchN(0, [#Project])
boolGaugeAccepted: _ok & {metricDescriptors: "custom.googleapis.com/a": _md & {valueType: "BOOL"}} & matchN(1, [#Project])
descriptorKept: _descriptor.lifecycle & {prevent_destroy: true}
foreignMetricRefused: _ok & {metricDescriptors: "compute.googleapis.com/x": {displayName: "x", description: "x"}} & matchN(0, [#Project])

// An alert subscriber: a topic Monitoring publishes to, a pull subscription, the channel, and the
// channel sent to every policy and check but those that opt out.
_subscriber: #Plan & {
	backend: _plan.backend
	state: projects: "example-project-123": {
		billing:  "billingAccounts/AAAAAA-BBBBBB-CCCCCC"
		adoptAll: true
		apis: "monitoring.googleapis.com": true
		apis: "pubsub.googleapis.com":     true
		notificationChannels: oncall: email: "oncall@example.com"
		alertSubscribers: "my-app": {file: "config/subscriber.json", subscribers: {"user:ops@example.com": true}}
		alertPolicies: "my-app-journeys": {file: "config/alerts.json", channels: ["oncall"]}
		alertPolicies: "my-app-subscriber": {channels: ["oncall"], toSubscribers: false, policies: lag: {displayName: "L", expr: "vector(1)", duration: "60s", documentation: "d", labels: {}}}
		uptimeChecks: "example-com": {host: "example.com", channels: ["oncall"]}
	}
}
_sub:                    _subscriber.tofu.resource
_subTopic:               _sub.google_pubsub_topic.example_project_123_my_app
_subSub:                 _sub.google_pubsub_subscription.example_project_123_my_app
_subChannel:             _sub.google_monitoring_notification_channel.example_project_123_my_app
_subRef:                 "$" + "{google_monitoring_notification_channel.example_project_123_my_app.id}"
subscriberTopicFromFile: _subTopic.name & "$"+"{jsondecode(file(\"$"+"{path.module}/../config/subscriber.json\")).topic}"
subscriberPull: _subSub & {ack_deadline_seconds: "$" + "{jsondecode(file(\"$" + "{path.module}/../config/subscriber.json\")).ackDeadlineSeconds}", expiration_policy: ttl: "", retain_acked_messages: false}
subscriberRetention: _subSub.message_retention_duration & "$"+"{jsondecode(file(\"$"+"{path.module}/../config/subscriber.json\")).messageRetentionDuration}"
subscriberNoPush: [for k, _ in _subSub if k == "push_config" {k}] & []
subscriberPublisher: _sub.google_pubsub_topic_iam_member.example_project_123_my_app_publisher & {role: "roles/pubsub.publisher", member: "serviceAccount:service-" + "$" + "{data.google_project.example_project_123_my_app.number}@gcp-sa-monitoring-notification.iam.gserviceaccount.com"}
subscriberPuller: _sub.google_pubsub_subscription_iam_member.example_project_123_my_app_user_ops_example_com & {role: "roles/pubsub.subscriber", member: "user:ops@example.com"}
subscriberChannel: _subChannel & {type: "pubsub", display_name: "my-app", labels: topic: "$" + "{google_pubsub_topic.example_project_123_my_app.id}"}
subscriberChannelAfterTopicGrant: list.Contains(_subChannel.depends_on, "google_pubsub_topic_iam_member.example_project_123_my_app_publisher") & true
subscriberOnFilePolicy: _sub.google_monitoring_alert_policy.example_project_123_my_app_journeys.notification_channels & ["$" + "{google_monitoring_notification_channel.example_project_123_oncall.id}", _subRef]
subscriberOnUptime: _sub.google_monitoring_alert_policy.example_project_123_example_com_uptime.notification_channels & ["$" + "{google_monitoring_notification_channel.example_project_123_oncall.id}", _subRef]
subscriberOptOut: _sub.google_monitoring_alert_policy.example_project_123_my_app_subscriber_lag.notification_channels & ["$" + "{google_monitoring_notification_channel.example_project_123_oncall.id}"]
subscriberNeverImported: [for i in _subscriber.tofu.import if strings.HasPrefix(i.to, "google_pubsub") || strings.HasPrefix(i.to, "google_monitoring") {i}] & []
// The defaults: no subscriber member, every policy sent.
subscriberDefaults: _ok & {alertSubscribers: x: {file: "a.json"}} & matchN(1, [#Project])
subscriberNoMembers: (#Project & {alertSubscribers: x: {file: "a.json"}}).alertSubscribers.x.subscribers & {}
policiesSentByDefault: (#AlertPolicies & {policies: {}, channels: []}).toSubscribers & true
// Its channel is made beside it, and a pubsub channel naming a topic that no subscriber makes is refused.
subscriberMakesChannel: (#Project & {alertSubscribers: x: {file: "a.json"}}).notificationChannels.x.pubsub.topic & "x"
unknownTopicRefused: _ok & {notificationChannels: o: pubsub: topic: "nobody"} & matchN(0, [#Project])
topicNeedsJson: _ok & {alertSubscribers: x: {file: "a.txt"}} & matchN(0, [#Project])
// Everyone may never pull the alerts, and an opt-out is enforced: a policy that skips a subscriber does not name
// its channel, and a topic has one channel.
everyoneRefused: _ok & {alertSubscribers: x: {file: "a.json", subscribers: allUsers: true}} & matchN(0, [#Project])
authenticatedRefused: _ok & {alertSubscribers: x: {file: "a.json", subscribers: allAuthenticatedUsers: true}} & matchN(0, [#Project])
_one: _ok & {alertSubscribers: x: {file: "a.json"}, alertSubscribers: y: {file: "b.json"}}
optOutNamingRefused: _one & {alertPolicies: p: {file: "a.json", channels: ["x"], toSubscribers: false}} & matchN(0, [#Project])
optOutListNamingRefused: _one & {alertPolicies: p: {file: "a.json", channels: ["x"], toSubscribers: ["x"]}} & matchN(0, [#Project])
optOutOtherNamed: _one & {alertPolicies: p: {file: "a.json", channels: ["x"], toSubscribers: ["y"]}} & matchN(1, [#Project])
optOutUptimeRefused: _one & {uptimeChecks: u: {host: "a.co", channels: ["x"], toSubscribers: false}} & matchN(0, [#Project])
secondChannelRefused: _one & {notificationChannels: other: pubsub: topic: "x"} & matchN(0, [#Project])
skipNone: (#skip & {to: true, names: ["x", "y"]}).out & []
skipAll: (#skip & {to: false, names: ["x", "y"]}).out & ["x", "y"]
skipListed: (#skip & {to: ["y"], names: ["x", "y"]}).out & ["y"]
chansSkipListed: (#chans & {in: ["o"], subs: ["x", "y"], to: ["y"]}).out & ["o", "x"]
// The topic and the subscription are kept (their names are ForceNew), and the agent that publishes is made first.
subscriberTopicKept: _subTopic.lifecycle & {prevent_destroy: true}
subscriberSubKept: _subSub.lifecycle & {prevent_destroy: true}
_subAgent: _sub.google_project_service_identity.example_project_123_my_app
subscriberAgentMade: _subAgent & {provider: "google-beta.example_project_123", service: "monitoring.googleapis.com", project: "example-project-123"}
subscriberGrantAfterAgent: _sub.google_pubsub_topic_iam_member.example_project_123_my_app_publisher.depends_on & ["google_project_service_identity.example_project_123_my_app"]
subscriberBetaProvider: [for p in _subscriber.tofu.provider["google-beta"] if p.alias == "example_project_123" {p}] & [_]

// Adopted by the topic and the channel together: one without the other is no subscriber of a policy.
_subDraft: #Plan & {
	backend: _plan.backend
	state: projects: "example-project-123": {
		billing: "billingAccounts/AAAAAA-BBBBBB-CCCCCC"
		adopt: topics: ["my-app"]
		adopt: alertPolicies: ["j"]
		adopt: notificationChannels: ["oncall"]
		notificationChannels: oncall: email: "oncall@example.com"
		alertSubscribers: "my-app": {file: "config/subscriber.json"}
		alertPolicies: j: {file: "config/alerts.json", channels: ["oncall"]}
	}
}
_sd: _subDraft.tofu.resource
channelWithoutTopicRefused: _ok & {adoptAll: false, adopt: notificationChannels: ["o"], notificationChannels: o: pubsub: topic: "t", alertSubscribers: t: {file: "a.json"}} & matchN(0, [#Project])
draftTopicMade: _sd.google_pubsub_topic.example_project_123_my_app.project & "example-project-123"
draftNoChannelNoSend: _sd.google_monitoring_alert_policy.example_project_123_j.notification_channels & ["$" + "{google_monitoring_notification_channel.example_project_123_oncall.id}"]

// A policy group with neither a file nor policies is refused.
emptyPolicies: _ok & {notificationChannels: o: email: "a@b.co", alertPolicies: x: {channels: ["o"]}} & matchN(0, [#Project])

// A file's secret version replaced is abandoned, not deleted: the verbs let it through.
abandonNoDeletion: strings.Contains(_verbs, "$c.change.before?.deletion_policy? == 'ABANDON'") & true

// A service kept running with its CPU, a domain, a user whose password OpenTofu makes, and a
// sidecar that reads a secret file (a Managed Prometheus collector's scrape configuration).
_always: #Plan & {
	backend: _plan.backend
	state: projects: "example-project-123": {
		billing:  "billingAccounts/AAAAAA-BBBBBB-CCCCCC"
		adoptAll: true
		apis: "run.googleapis.com": true
		serviceAccounts: "app-svc": displayName: "app-svc"
		secrets: {
			"db-password": {source: "OpenTofu", made: true, accessors: "serviceAccount:app-svc@example-project-123.iam.gserviceaccount.com": true}
			"db-url": {source: "OpenTofu", made: true, accessors: "serviceAccount:app-svc@example-project-123.iam.gserviceaccount.com": true}
			"scrape": {source: "the repository", file: "config/token.txt", accessors: "serviceAccount:app-svc@example-project-123.iam.gserviceaccount.com": true}
			"cfg": {source: "the state", made: true, text: "a: 1\n", accessors: "serviceAccount:app-svc@example-project-123.iam.gserviceaccount.com": true}
			"key": {source: "OpenTofu", made: true, random: true, accessors: "serviceAccount:app-svc@example-project-123.iam.gserviceaccount.com": true}
			"client-id": {source: "the operator", made: true, placeholder: "unset", accessors: "serviceAccount:app-svc@example-project-123.iam.gserviceaccount.com": true}
		}
		sqlUsers: "db-1": app: {password: "db-password", url: "db-url", database: "app", query: "&options=-c%20role%3Dviewer"}
		sqlBackups: "db-1": {databaseVersion: "POSTGRES_18", tier: "db-f1-micro", startTime: "07:00"}
		runServices: always: {
			location:       "us-central1"
			image:          "registry.example.com/exporter:1"
			port:           9399
			serviceAccount: "app-svc@example-project-123.iam.gserviceaccount.com"
			cpu:            "250m"
			memory:         "128Mi"
			timeout:        "60s"
			maxInstances:   1
			minInstances:   1
			concurrency:    1
			cpuIdle:        false
			domain:         "metrics.example.com"
			secretEnv: DSN: "db-url"
			secretFiles: "/z": {secret: "cfg", path: "c.yml"}
			sqlInstances: ["example-project-123:us-central1:db-1"]
			sidecars: gmp: {image: "registry.example.com/gmp:1", args: [], cpu: "100m", memory: "128Mi", secretFiles: "/etc/rungmp": {secret: "scrape", path: "config.yaml"}}
		}
	}
}
_al: _always.tofu.resource
alwaysOn: _al.google_cloud_run_v2_service.example_project_123_always.template.scaling & {min_instance_count: 1, max_instance_count: 1}
alwaysConcurrency: _al.google_cloud_run_v2_service.example_project_123_always.template.max_instance_request_concurrency & 1
alwaysCpu: [for c in _al.google_cloud_run_v2_service.example_project_123_always.template.containers {c.resources.cpu_idle}] & [false, false]
alwaysDomain: _al.google_cloud_run_domain_mapping.example_project_123_always & {name: "metrics.example.com", metadata: namespace: "example-project-123"}
alwaysSidecarMount: [for c in _al.google_cloud_run_v2_service.example_project_123_always.template.containers if c.name == "gmp" {c.volume_mounts}][0] & [{name: "scrape", mount_path: "/etc/rungmp"}]
alwaysScrapeVolume: [for v in _al.google_cloud_run_v2_service.example_project_123_always.template.volumes if v.name == "scrape" {v.secret.items[0].path}] & ["config.yaml"]
alwaysUserPassword: _al.google_sql_user.example_project_123_db_1_app.password & "$"+"{random_password.example_project_123_db_1_app.result}"
alwaysUserUrl:      _al.google_secret_manager_secret_version.example_project_123_db_1_app_url.secret_data & "postgresql://app:$"+"{random_password.example_project_123_db_1_app.result}@localhost/app?host=/cloudsql/example-project-123:us-central1:db-1&options=-c%20role%3Dviewer"
alwaysUserWaits:    list.Contains(_al.google_cloud_run_v2_service.example_project_123_always.depends_on, "google_secret_manager_secret_version.example_project_123_db_1_app_url") & true
alwaysRandom:       _always.tofu.terraform.required_providers.random.source & "hashicorp/random"
alwaysNoImport: [for i in _always.tofu.import if strings.HasPrefix(i.to, "google_sql_user") || strings.HasPrefix(i.to, "google_cloud_run_domain_mapping") {i}] & []
// A service that keeps no instance and its CPU idle (the default) writes neither.
defaultScaling: _s.google_cloud_run_v2_service.example_project_123_my_app.template.scaling & {max_instance_count: 2}
defaultNoMin: [for k, _ in _s.google_cloud_run_v2_service.example_project_123_my_app.template.scaling if k == "min_instance_count" {k}] & []
alwaysText: _al.google_secret_manager_secret_version.example_project_123_cfg & {secret_data: "a: 1\n", deletion_policy: "ABANDON"}
alwaysRandomKey: _al.google_secret_manager_secret_version.example_project_123_key.secret_data & "$"+"{random_password.example_project_123_key.result}"
// A secret has one source of value.
twoSources: _ok & {secrets: x: {source: "s", accessors: {}, file: "a", text: "b"}} & matchN(0, [#Project])
alwaysPlaceholder: _al.google_secret_manager_secret_version.example_project_123_client_id & {secret_data: "unset", lifecycle: ignore_changes: ["secret_data", "enabled"]}
// A user's credentials are read at the version OpenTofu made, so a new password is a new revision.
alwaysUserPinned: [for e in _al.google_cloud_run_v2_service.example_project_123_always.template.containers[0].env if e.name == "DSN" {e.value_source.secret_key_ref.version}] & ["$" + "{google_secret_manager_secret_version.example_project_123_db_1_app_url.version}"]
// The service's own secret files come first, in the order of their directories, as they always did;
// a sidecar-only one follows (an existing service's volumes are not reordered by a sidecar's).
alwaysVolumeOrder: [for v in _al.google_cloud_run_v2_service.example_project_123_always.template.volumes {v.name}] & ["cfg", "scrape", "cloudsql"]
// An instance whose backups alone are this state's: imported, never destroyed, and every setting
// but its backups (and the version and tier the provider requires) left to its owner.
alwaysBackups: _al.google_sql_database_instance.example_project_123_db_1 & {
	name:                "db-1"
	database_version:    "POSTGRES_18"
	deletion_protection: true
	settings: backup_configuration: {enabled: true, start_time: "07:00", point_in_time_recovery_enabled: true, transaction_log_retention_days: 3, backup_retention_settings: {retained_backups: 7, retention_unit: "COUNT"}}
	lifecycle: prevent_destroy: true
}
alwaysBackupsKeepsFlags: list.Contains(_al.google_sql_database_instance.example_project_123_db_1.lifecycle.ignore_changes, "settings[0].database_flags") & true
alwaysBackupsKeepsTier:  list.Contains(_al.google_sql_database_instance.example_project_123_db_1.lifecycle.ignore_changes, "settings[0].tier") & true
alwaysBackupsNotOwned: [for a in _al.google_sql_database_instance.example_project_123_db_1.lifecycle.ignore_changes if strings.Contains(a, "backup_configuration") {a}] & []
alwaysBackupsImported: [for i in _always.tofu.import if i.to == "google_sql_database_instance.example_project_123_db_1" {i.id}] & ["projects/example-project-123/instances/db-1"]
// A start that is not on the hour, or more logs than Enterprise keeps, is refused.
backupsOffHour: _ok & {sqlBackups: x: {databaseVersion: "POSTGRES_18", tier: "t", startTime: "07:30"}} & matchN(0, [#Project])
backupsTooManyLogDays: _ok & {sqlBackups: x: {databaseVersion: "POSTGRES_18", tier: "t", startTime: "07:00", transactionLogDays: 8}} & matchN(0, [#Project])

// Workload identity pools: a pool and a provider with uploaded keys, made and never imported.
_wif: #Plan & {
	backend: _plan.backend
	state: projects: "example-project-123": {
		billing: "billingAccounts/AAAAAA-BBBBBB-CCCCCC"
		workloadIdentityPools: node: {
			displayName: "Node"
			providers: "k3s-oidc": {
				issuer: "https://kubernetes.default.svc.cluster.local"
				jwks:   "{\"keys\":[]}"
				allowedAudiences: ["node-k3s"]
				mapping: "google.subject": "assertion.sub"
			}
		}
		adopt: workloadIdentityPools: ["node"]
	}
}
_wi: _wif.tofu.resource
wifPool: _wi.google_iam_workload_identity_pool.example_project_123_node & {workload_identity_pool_id: "node", display_name: "Node"}
wifProvider: _wi.google_iam_workload_identity_pool_provider.example_project_123_node_k3s_oidc & {
	workload_identity_pool_provider_id: "k3s-oidc"
	attribute_mapping: "google.subject": "assertion.sub"
	oidc: {issuer_uri: "https://kubernetes.default.svc.cluster.local", allowed_audiences: ["node-k3s"], jwks_json: "{\"keys\":[]}"}
}
wifNeverImported: [for i in _wif.tofu.import if strings.Contains(i.to, "workload_identity") {i}] & []
// A provider without a subject mapping or a https issuer is refused.
wifHttpIssuer: _ok & {workloadIdentityPools: x: providers: y: {issuer: "http://a", mapping: "google.subject": "a"}} & matchN(0, [#Project])
wifNoSubject: _ok & {workloadIdentityPools: x: providers: y: {issuer: "https://a", mapping: a: "b"}} & matchN(0, [#Project])
wifShortId: _ok & {workloadIdentityPools: x: providers: k3s: {issuer: "https://a", mapping: "google.subject": "a"}} & matchN(0, [#Project])

// Retiring (#Project.retire): held, a resource is imported with its deletion protection off and
// nothing else configured to change; dropped, it is in no configuration, so the apply destroys it.
_retire: #Plan & {
	backend: _plan.backend
	state: projects: "example-project-123": {
		billing: "billingAccounts/AAAAAA-BBBBBB-CCCCCC"
		retire: {
			runServices: {"old-app": phase: "hold", "older-app": phase: "drop"}
			runJobs: "old-app-initdb": phase:      "hold"
			schedulerJobs: "old-app-clock": phase: "hold"
			sqlInstances: "old-app-db": {phase: "hold", databaseVersion: "POSTGRES_18", tier: "db-f1-micro"}
			buckets: {"old-app-blobs": {phase: "hold", location: "US"}, "older-app-blobs": {phase: "drop", location: "US"}}
		}
	}
}
_retireIms: {for i in _retire.tofu.import {(i.to): i.id}}
retireHoldImports: _retireIms & {
	"google_cloud_run_v2_service.example_project_123_old_app":      "projects/example-project-123/locations/us-central1/services/old-app"
	"google_cloud_run_v2_job.example_project_123_old_app_initdb":   "projects/example-project-123/locations/us-central1/jobs/old-app-initdb"
	"google_cloud_scheduler_job.example_project_123_old_app_clock": "projects/example-project-123/locations/us-central1/jobs/old-app-clock"
	"google_sql_database_instance.example_project_123_old_app_db":  "projects/example-project-123/instances/old-app-db"
	"google_storage_bucket.old_app_blobs":                          "example-project-123/old-app-blobs"
}
// A held bucket is emptied by the drop's destroy, and nothing but force_destroy is configured to change.
retireHoldBucket: [
	_retire.tofu.resource.google_storage_bucket.old_app_blobs.force_destroy,
	_retire.tofu.resource.google_storage_bucket.old_app_blobs.location,
	len(_retire.tofu.resource.google_storage_bucket.old_app_blobs.lifecycle.ignore_changes) > 5,
] & [true, "US", true]
retireDroppedBucketLeavesNothing: [for a, _ in _retireIms if strings.Contains(a, "older_app_blobs") {a}] & []
retireBucketKeptRefused: _ok & {buckets: "old-blobs": {location: "US", uniformAccess: true, publicPrevention: "enforced"}, retire: buckets: "old-blobs": {phase: "hold", location: "US"}} & matchN(0, [#Project])
retireDropsLeaveNothing: [for a, _ in _retireIms if strings.Contains(a, "older_app") {a}] & []
retireHoldUnprotects: [
	_retire.tofu.resource.google_cloud_run_v2_service.example_project_123_old_app.deletion_protection,
	_retire.tofu.resource.google_cloud_run_v2_job.example_project_123_old_app_initdb.deletion_protection,
	_retire.tofu.resource.google_sql_database_instance.example_project_123_old_app_db.deletion_protection,
	_retire.tofu.resource.google_sql_database_instance.example_project_123_old_app_db.settings.deletion_protection_enabled,
] & [false, false, false, false]
retireKeptRefused: _ok & {sqlBackups: "old-db": {databaseVersion: "POSTGRES_18", tier: "db-f1-micro", startTime: "07:00"}, retire: sqlInstances: "old-db": {phase: "hold", databaseVersion: "POSTGRES_18", tier: "db-f1-micro"}} & matchN(0, [#Project])

// Forgetting (#State.forget): an address leaves the state with no delete, as a removed block that
// does not destroy; a plan without one has none, and an address both declared and forgotten is refused.
_forget: #Plan & {
	backend: _plan.backend
	state: {
		projects: "example-project-123": {
			billing: "billingAccounts/AAAAAA-BBBBBB-CCCCCC"
			apis: "run.googleapis.com": true
			adopt: apis: ["run.googleapis.com"]
		}
		forget: {
			"google_cloud_run_v2_service.example_project_123_gone":   "moved to another repository"
			"google_monitoring_alert_policy.example_project_123_old": "its app is served elsewhere"
		}
	}
}
forgetRemoved: _forget.tofu.removed & [
	{from: "google_cloud_run_v2_service.example_project_123_gone", lifecycle: destroy: false},
	{from: "google_monitoring_alert_policy.example_project_123_old", lifecycle: destroy: false},
]
forgetDeclaredRefused: {backend: _plan.backend, state: _plan.state & {forget: "google_storage_bucket.my_app_assets": "x"}} & matchN(0, [#Plan])
forgetNoneWithout: (_plan.tofu.removed == _|_) & true
forgetInstanceKeyRefused: {forget: "google_monitoring_alert_policy.x[\"a\"]": "x"} & matchN(0, [#State])
