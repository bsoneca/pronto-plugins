package tests

import (
	"list"
	"strings"

	"github.com/bsoneca/pronto-plugins/node/engine/schema"
)

// PRONTO-2066: a tenant's pods connect to its database as its owner, never as the postgres superuser. The objects are upstream's shapes (pronto k8s/schema/k8s.cue,
// runtime.cue, airlock.cue as of v1.19.9): the Cluster with the postgres superuser as the bootstrap owner, the initdb script, the migrate Job's URL, a runtime service.
// `cue vet -c ./node/engine/tests` holds each case; tenant.nu's check-objects holds the result against the approved shapes (release_test.nu).

_ownerSchemaEnv: [
	{name: "PGHOST", value: "database"},
	{name: "POSTGRES_USER", value: "postgres"},
	{name: "PGUSER", value: "postgres"},
	{name: "PGPASSWORD", valueFrom: secretKeyRef: {name: "app-db-postgres", key: "password"}},
]

// upstream's initdb script, as far as the engine's tuning reads it (the anchors are its text)
_upstreamInitdb: "set -euo pipefail\nmarker=x\nif [ \"$marker\" = \"pronto initdb\" ]; then\n  exit 0\nfi\nsource /usr/local/bin/docker-entrypoint.sh\ndocker_process_sql() { psql -v ON_ERROR_STOP=1 --username \"$POSTGRES_USER\" --no-password --no-psqlrc --dbname \"$POSTGRES_DB\" \"$@\"; }\ndocker_process_init_files /docker-entrypoint-initdb.d/*\npsql -XqAc \"COMMENT ON DATABASE x IS 'pronto initdb'\""

_ownerUpstream: {
	tokenRoles: [...string] | *["anon", "app_user", "service"]
	ns:         string
	host:       string
	reg:        string
	objects: list.Concat([
		[for o in (_fixture & {"ns": ns, "host": host, "reg": reg}).objects if !list.Contains(["Cluster", "Job", "Deployment"], o.kind) || (o.kind == "Deployment" && o.metadata.name == "app-caddy") {o}],
		[
			{
				apiVersion: "postgresql.cnpg.io/v1"
				kind:       "Cluster"
				metadata:   {name: "app-db", namespace: ns}
				spec: {
					instances: 1
					postgresql: parameters: {wal_level: "logical", max_connections: "200"}
					imageName:             "\(reg)/app-database-base:18@sha256:\(_d)"
					postgresUID:           999
					postgresGID:           999
					enableSuperuserAccess: true
					superuserSecret: name: "app-db-postgres"
					managed: roles: [
						{name: "electric", ensure: "present", login: true, replication: true, bypassrls: true, passwordSecret: name: "app-electric-db"},
						{name: "authenticator", ensure: "present", login: true, inherit: false, inRoles: tokenRoles, passwordSecret: name: "app-authenticator-db"},
					]
					bootstrap: initdb: {database: "app", owner: "postgres", localeProvider: "icu", icuLocale: "und", secret: name: "app-db-postgres"}
					storage: size:     "1Gi"
				}
			},
			{
				apiVersion: "batch/v1"
				kind:       "Job"
				metadata:   {name: "app-initdb", namespace: ns}
				spec: template: spec: containers: [{name: "initdb", image: "\(reg)/app-database:18@sha256:\(_d)", env: _ownerSchemaEnv, command: ["bash", "-c", _upstreamInitdb]}]
			},
			{
				apiVersion: "batch/v1"
				kind:       "Job"
				metadata:   {name: "app-migrate", namespace: ns}
				spec: template: spec: containers: [{name: "migrate", image: "\(reg)/app-migrate:latest@sha256:\(_d)", env: list.Concat([_ownerSchemaEnv, [{name: "DATABASE_URL", value: "postgres://postgres:$(PGPASSWORD)@database:5432/app?sslmode=disable"}]])}]
			},
			{
				apiVersion: "apps/v1"
				kind:       "Deployment"
				metadata:   {name: "app-crud", namespace: ns}
				spec: {
					replicas: 1
					template: spec: containers: [{name: "crud", image: "\(reg)/app-crud:latest@sha256:\(_d)", env: [
						{name: "PGPASSWORD", valueFrom: secretKeyRef: {name: "app-db-postgres", key: "password"}},
						{name: "DATABASE_URL", value: "postgresql://postgres:$(PGPASSWORD)@database:5432/app?sslmode=disable"},
						{name: "OTHER", value: "kept"},
					]}]
				}
			},
		],
	])
}

_tenantOwner: schema.#Manifests & {
	release:  schema.#Release & _tenantBase & {database: {}}
	app:      {name: "app", namespace: _tenantNs, image: pushed: "database-base": {tag: "18", digest: "sha256:\(_d)"}}
	upstream: (_ownerUpstream & {ns: _tenantNs, host: _tenantHost, reg: "127.0.0.1:5000/\(_tenantNs)"}).objects
}

// the same objects in an operator's own (not a tenant's) release: left as upstream renders them
_operatorOwner: schema.#Manifests & {
	release:  schema.#Release & _base & {database: {}}
	upstream: (_ownerUpstream & {ns: "app", host: "app.example.com", reg: "127.0.0.1:5000"}).objects
}

_ownerOf: {
	kind: string
	name: string
	m:    _
	out:  [for o in m.objects if o.kind == kind && o.metadata.name == name {o}][0]
}

cases: {
	"a tenant's schema Jobs and runtime service log in as the database's owner, from <app>-db-app, and never read <app>-db-postgres": {
		_job:  (_ownerOf & {kind: "Job", name: "app-initdb", m: _tenantOwner}).out.spec.template.spec.containers[0]
		_migJob: (_ownerOf & {kind: "Job", name: "app-migrate", m: _tenantOwner}).out
		_mig:  _migJob.spec.template.spec.containers[0]
		_crud: (_ownerOf & {kind: "Deployment", name: "app-crud", m: _tenantOwner}).out.spec.template.spec.containers[0]
		_got: {
			initdb:  _job.env
			migrate: [for e in _mig.env if e.name == "DATABASE_URL" || e.name == "PGUSER" || e.name == "PGPASSWORD" {e}]
			crud:    _crud.env
			reads:   len([for c in [_job, _mig, _crud] for e in c.env if e.valueFrom != _|_ if strings.HasSuffix(e.valueFrom.secretKeyRef.name, "-db-postgres") {e}])
			// the migrate Job's wait-database init container logs in as the owner too: it reads no <app>-db-postgres either
			waitReads: len([for c in _migJob.spec.template.spec.initContainers for e in c.env if e.valueFrom != _|_ if strings.HasSuffix(e.valueFrom.secretKeyRef.name, "-db-postgres") {e}])
			waitSameEnv: _migJob.spec.template.spec.initContainers[0].env == _mig.env
		}
		// PGUSER comes first, where upstream had it after other variables, so a $(PGUSER) is always defined before it is read
		_want: close({
			initdb: [
				{name: "PGUSER", valueFrom: secretKeyRef: {name: "app-db-app", key: "username"}},
				{name: "PGHOST", value: "database"},
				{name: "POSTGRES_USER", valueFrom: secretKeyRef: {name: "app-db-app", key: "username"}},
				{name: "PGPASSWORD", valueFrom: secretKeyRef: {name: "app-db-app", key: "password"}},
			]
			migrate: [
				{name: "PGUSER", valueFrom: secretKeyRef: {name: "app-db-app", key: "username"}},
				{name: "PGPASSWORD", valueFrom: secretKeyRef: {name: "app-db-app", key: "password"}},
				{name: "DATABASE_URL", value: "postgres://$(PGUSER):$(PGPASSWORD)@database:5432/app?sslmode=disable"},
			]
			crud: [
				{name: "PGUSER", valueFrom: secretKeyRef: {name: "app-db-app", key: "username"}},
				{name: "PGPASSWORD", valueFrom: secretKeyRef: {name: "app-db-app", key: "password"}},
				{name: "DATABASE_URL", value: "postgresql://$(PGUSER):$(PGPASSWORD)@database:5432/app?sslmode=disable"},
				{name: "OTHER", value: "kept"},
				{name: "PGRST_DB_POOL", value: "32"},
			]
			reads:       0
			waitReads:   0
			waitSameEnv: true
		})
	}
	"a PGUSER upstream states after the variable that uses it is moved before it, and one of the container's own is left": {
		_late: (_ownerLogin & {
			env: [
				{name: "DATABASE_URL", value: "postgres://postgres:$(PGPASSWORD)@database/x"},
				{name: "PGUSER", value: "postgres"},
				{name: "PGPASSWORD", valueFrom: secretKeyRef: {name: "app-db-postgres", key: "password"}},
			]
		}).out
		_own: (_ownerLogin & {
			env: [
				{name: "PGUSER", value: "mine"},
				{name: "PGPASSWORD", valueFrom: secretKeyRef: {name: "app-db-postgres", key: "password"}},
			]
		}).out
		_got: close({late: [for e in _late {e.name}], own: _own})
		_want: close({
			late: ["PGUSER", "DATABASE_URL", "PGPASSWORD"]
			own:  [{name: "PGUSER", value: "mine"}, {name: "PGPASSWORD", valueFrom: secretKeyRef: {name: "app-db-app", key: "password"}}]
		})
	}
	"an operator's own release keeps upstream's postgres login": {
		_mig:  (_ownerOf & {kind: "Job", name: "app-migrate", m: _operatorOwner}).out.spec.template.spec.containers[0]
		_got:  [for e in _mig.env if e.name == "PGUSER" {e}]
		_want: [{name: "PGUSER", value: "postgres"}]
	}
	"a tenant's database is owned by a role of its own, which CloudNativePG gives a generated password: no bootstrap secret, no superuser owner": {
		_c:    (_ownerOf & {kind: "Cluster", name: "app-db", m: _tenantOwner}).out
		_got:  _c.spec.bootstrap
		_want: close({initdb: close({database: "app", owner: "app", localeProvider: "icu", icuLocale: "und"})})
	}
	"an operator's own database keeps the owner and the bootstrap secret upstream renders": {
		_c:    (_ownerOf & {kind: "Cluster", name: "app-db", m: _operatorOwner}).out
		_got:  _c.spec.bootstrap.initdb
		_want: close({database: "app", owner: "postgres", localeProvider: "icu", icuLocale: "und", secret: close({name: "app-db-postgres"})})
	}
	"a tenant's roles are managed by the operator: the token roles, and the owner with login, BYPASSRLS and the token roles, its password left to CloudNativePG": {
		_c: (_ownerOf & {kind: "Cluster", name: "app-db", m: _tenantOwner}).out
		_got: {
			names:   [for r in _c.spec.managed.roles {r.name}]
			nologin: [for r in _c.spec.managed.roles if !r.login {r.name}]
			bypass:  [for r in _c.spec.managed.roles if r.bypassrls != _|_ if r.bypassrls {r.name}]
			owner:   [for r in _c.spec.managed.roles if r.name == "app" {r}][0]
		}
		_want: close({
			names:   ["electric", "authenticator", "anon", "app_user", "service", "app"]
			nologin: ["anon", "app_user", "service"]
			bypass:  ["electric", "service", "app"]
			owner:   close({name: "app", ensure: "present", login: true, bypassrls: true, inRoles: ["anon", "app_user", "service"]})
		})
	}
	"a tenant's initdb waits for its managed roles, bounds the database, and runs a copy of the image's initdb directory without the statements only a superuser may run": {
		_cmd: (_ownerOf & {kind: "Job", name: "app-initdb", m: _tenantOwner}).out.spec.template.spec.containers[0].command[2]
		// what bash runs (the kubelet reads `$$` as `$`)
		_ran: strings.Replace(_cmd, "$$", "$", -1)
		_got: close({
			waits:       strings.Contains(_ran, "want=6\n")
			names:       strings.Contains(_ran, "rolname IN ('electric','authenticator','anon','app_user','service','app')")
			bounds:      strings.Contains(_ran, "SET statement_timeout = '30s'") && strings.Contains(_ran, "SET lock_timeout = '5s'") && strings.Contains(_ran, "SET idle_in_transaction_session_timeout = '60s'")
			waitFirst:   strings.Index(_ran, "want=6") < strings.Index(_ran, "set -euo pipefail")
			copies:      strings.Contains(_ran, "cp /docker-entrypoint-initdb.d/* \"$initdir\"/")
			noPasswords: strings.Contains(_ran, "rm -f \"$initdir\"/899_role_passwords.sh")
			rolesOnly:   strings.Contains(_ran, "\"$initdir\"/*_roles.sql")
			unexpected:  strings.Contains(_ran, "has a role statement only a superuser may run")
			runsCopy:    strings.Contains(_ran, "docker_process_init_files \"$initdir\"/*")
			original:    strings.Contains(_ran, "docker_process_init_files /docker-entrypoint-initdb.d/*")
		})
		_want: close({waits: true, names: true, bounds: true, waitFirst: true, copies: true, noPasswords: true, rolesOnly: true, unexpected: true, runsCopy: true, original: false})
	}
	"an operator's own initdb runs the image's directory as upstream renders it": {
		_cmd:  (_ownerOf & {kind: "Job", name: "app-initdb", m: _operatorOwner}).out.spec.template.spec.containers[0].command[2]
		_got:  strings.Contains(_cmd, "docker_process_init_files /docker-entrypoint-initdb.d/*") && !strings.Contains(_cmd, "initdir") && !strings.Contains(_cmd, "managed roles")
		_want: true
	}
	"a tenant named like a role of its database (a token role) is refused, one that is not passes": {
		_got:  close({named: len((_tenantNamed & {tokenRoles: ["anon", "app"]}).violations), plain: len((_tenantNamed & {tokenRoles: ["anon", "service"]}).violations)})
		_want: close({named: 1, plain: 0})
	}
}

// the container's env of a tenant's release, as #TuneDatabaseLogin leaves it
_ownerLogin: {
	env: [...]
	out: (schema.#TuneDatabaseLogin & {
		release: schema.#Release & _tenantBase & {database: {}}
		in:      {apiVersion: "batch/v1", kind: "Job", metadata: {name: "app-x", namespace: _tenantNs}, spec: template: spec: containers: [{name: "x", image: "i", "env": env}]}
	}).out.spec.template.spec.containers[0].env
}

// a tenant release whose database's token roles are `tokenRoles`: the violations that name the app's own name as a role's
_tenantNamed: {
	tokenRoles: [...string]
	_m: schema.#Manifests & {
		release:  schema.#Release & _tenantBase & {database: {}}
		app:      {name: "app", namespace: _tenantNs, image: pushed: "database-base": {tag: "18", digest: "sha256:\(_d)"}}
		upstream: (_ownerUpstream & {"tokenRoles": tokenRoles, ns: _tenantNs, host: _tenantHost, reg: "127.0.0.1:5000/\(_tenantNs)"}).objects
	}
	violations: [for v in _m.violations if strings.Contains(v, "is the name of a role of the database") {v}]
}
