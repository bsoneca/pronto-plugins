# Releases the identity broker to Cloud Run, the one an operator serves for every
# pronto-identity app: bin/pronto-identity-broker release --project P --domain D
#
# The broker keeps nothing but BROKER_SECRET, which Secret Manager holds and this
# generates once, and its one-time codes, in memory: so one instance at most. The
# provider's client is the operator's, registered once with the provider for
# https://<domain>/callback/<provider>; its secret is stored by the operator under
# <service>-google-client-secret, never passed through here.

const here = path self .
const deno = "denoland/deno:distroless-2.5.0@sha256:5c4530d4babe37ded3566803e9498e2b5d643b915cce701d8b7b82f87a86629e"

# gcloud on the Python pinned beside it, never on the virtualenv it shares with every other gcloud
# on the machine (~/.config/gcloud/virtenv): another gcloud rebuilds that on its own Python, and a
# Python this gcloud predates crashes it (3.14: "module 'ssl' has no attribute 'PROTOCOL_TLSv1'").
def --wrapped run-gcloud [...args] {
	let input = $in
	$input | with-env {CLOUDSDK_PYTHON: python3.12, CLOUDSDK_PYTHON_SITEPACKAGES: "0"} { ^$env.SAYT_MISE_BIN exec gcloud@589.0.0 python@3.12.11 -- gcloud --quiet ...$args | complete }
}
def --wrapped gc [...args] {
	let input = $in
	let r = ($input | run-gcloud ...$args)
	if $r.exit_code != 0 { error make {msg: $"gcloud ($args | str join ' '): ($r.stderr | str trim)"} }
	$r.stdout
}
def --wrapped exists [...args]: nothing -> bool {
	(run-gcloud ...$args).exit_code == 0
}

# The domain onto the service, through Cloud Run's domain-mapping API (gcloud
# reaches it only from its beta component); its DNS records, once Google has them.
def map-domain [domain: string, service: string, project: string, region: string] {
	let api = $"https://($region)-run.googleapis.com/apis/domains.cloudrun.com/v1/namespaces/($project)/domainmappings"
	let auth = [Authorization $"Bearer (gc auth print-access-token | str trim)"]
	let got = (http get --full --allow-errors --headers $auth $"($api)/($domain)")
	let mapping = if $got.status == 404 {
		let made = (http post --full --allow-errors --headers $auth --content-type application/json $api {
			apiVersion: "domains.cloudrun.com/v1", kind: "DomainMapping"
			metadata: {name: $domain, namespace: $project}
			spec: {routeName: $service}
		})
		if $made.status >= 300 { error make {msg: $"($domain) is not mapped: ($made.body.error?.message? | default ($made.body | to json))"} }
		$made.body
	} else if $got.status >= 300 {
		error make {msg: $"($api)/($domain) answered ($got.status): ($got.body | to json)"}
	} else { $got.body }
	let ready = ($mapping.status?.conditions? | default [] | where type == "Ready" | get 0?)
	if ($ready.status? | default "") != "True" {
		print $"identity: ($domain) is mapped but not ready: ($ready.message? | default 'Google is still provisioning it')"
	}
	let records = ($mapping.status?.resourceRecords? | default [])
	if ($records | is-not-empty) { print $"identity: ($domain)'s DNS records:"; print ($records | select -o type name rrdata | table) }
}

export def main [
	--project: string             # The Google Cloud project
	--domain: string              # Where the broker answers, its issuer: id.example.com
	--google-client-id: string    # The operator's Google client, registered for https://<domain>/callback/google
	--phone-project: string = ""     # The Firebase project whose Identity Platform texts the phone's codes; none, no phone
	--phone-api-key: string = ""     # Its Web app's public key, which must admit https://<domain>/* as a referrer
	--phone-app-id: string = ""      # Its Web app's id
	--phone-admit: string = ""       # Where the page asks for a code: the owner of the project's beforeSendSms gate
	--phone-tenants: string = ""     # The origins that may offer the phone, comma-separated
	--phone-otp: string = "firebase" # Who issues the codes: firebase (Identity Platform), or broker (the broker itself, texting through --phone-sms)
	--phone-sms: string = ""         # With --phone-otp broker: the SMS sender's name (broker/otp.ts SMS_PROVIDERS)
	--phone-sms-gate: string = ""    # With --phone-otp broker: the URL the broker asks, signed, before each SMS (identity/README.md "The phone")
	--phone-prove-tenants: string = "" # With --phone-otp broker: the origins that may learn a proven number (the prove step); none, off
	--region: string = "us-central1"
	--service: string = "identity-broker"
	--repository: string = "pronto"
] {
	if ([$project $domain $google_client_id] | any { is-empty }) { error make {msg: "--project, --domain and --google-client-id are all required"} }
	let p = $project
	let issuer = $"https://($domain)"
	let sa = $"($service)-run@($p).iam.gserviceaccount.com"
	let google_secret = $"($service)-google-client-secret"
	gc services enable run.googleapis.com artifactregistry.googleapis.com secretmanager.googleapis.com iam.googleapis.com --project $p | ignore
	if not (exists secrets describe $google_secret --project $p) {
		error make {msg: $"store the Google client secret first, never through this: read -rs S; printf '%s' \"$S\" | gcloud secrets create ($google_secret) --project ($p) --data-file=-"}
	}
	if not (exists secrets describe $"($service)-secret" --project $p) {
		^$env.SAYT_MISE_BIN exec python@3.12.11 -- python -I -c 'import secrets;print(secrets.token_urlsafe(48),end="")' | gc secrets create $"($service)-secret" --project $p --replication-policy automatic --data-file=- | ignore
	}
	if not (exists iam service-accounts describe $sa --project $p) {
		gc iam service-accounts create $"($service)-run" --project $p --display-name "identity broker on Cloud Run" | ignore
	}
	for s in [$"($service)-secret" $google_secret] {
		gc secrets add-iam-policy-binding $s --project $p --member $"serviceAccount:($sa)" --role roles/secretmanager.secretAccessor | ignore
	}
	if not (exists artifacts repositories describe $repository --location $region --project $p) {
		gc artifacts repositories create $repository --repository-format docker --location $region --project $p --description "pronto images" | ignore
	}

	# The broker's own files, on Deno as the plugin pins it, for Cloud Run's linux/amd64, built by
	# Cloud Build in the project: no Docker on the operator's machine.
	let work = (mktemp -d)
	mkdir $"($work)/broker/vendor"
	cp $"($here)/oidc.ts" $work
	cp $"($here)/broker/main.ts" $"($here)/broker/core.ts" $"($here)/broker/phone.ts" $"($here)/broker/otp.ts" $"($here)/broker/door.ts" $"($here)/broker/store.ts" $"($here)/broker/connect_retry.ts" $"($work)/broker/"
	cp $"($here)/broker/phone_spec.json" $"($work)/broker/"
	cp $"($here)/broker/facebook.ts" $"($here)/broker/facebook_spec.json" $"($work)/broker/"
	cp $"($here)/broker/vendor/postgres.js" $"($work)/broker/vendor/"
	$"FROM ($deno)\nWORKDIR /app\nCOPY oidc.ts /app/\nCOPY broker /app/broker\nRUN [\"deno\", \"cache\", \"/app/broker/main.ts\"]\nENV PORT=8080\nCMD [\"run\", \"--allow-net\", \"--allow-env\", \"/app/broker/main.ts\"]\n" | save $"($work)/Dockerfile"
	let host = $"($region)-docker.pkg.dev"
	let image = $"($host)/($p)/($repository)/($service)"
	gc builds submit $work --project $p --region $region --tag $"($image):release" --suppress-logs | ignore
	rm -rf $work
	let digest = (gc artifacts docker images describe $"($image):release" --format "value(image_summary.digest)" | str trim)
	if not ($digest | str starts-with "sha256:") { error make {msg: $"($image):release has no digest: ($digest)"} }

	# Each secret by its version now, not `latest`: a version stored since is a new revision,
	# where `latest` would reach only instances started after it.
	let version = {|name| gc secrets versions describe latest --secret $name --project $p --format "value(name)" | str trim | path basename }
	let broker_version = (do $version $"($service)-secret")
	let google_version = (do $version $google_secret)
	# The phone, when its project is named: each setting public (the page shows them), so plain env.
	let phone = if $phone_otp == "broker" {
		if ([$phone_sms $phone_sms_gate $phone_admit $phone_tenants] | any { is-empty }) {
			error make {msg: "--phone-otp broker needs --phone-sms, --phone-sms-gate, --phone-admit and --phone-tenants"}
		}
		if ($phone_project | is-not-empty) { error make {msg: "--phone-project is for --phone-otp firebase"} }
		[
			{name: "PHONE_OTP", value: "broker"}
			{name: "PHONE_SMS", value: $phone_sms}
			{name: "PHONE_SMS_GATE", value: $phone_sms_gate}
			{name: "PHONE_ADMIT", value: $phone_admit}
			{name: "PHONE_TENANTS", value: $phone_tenants}
		] ++ (if ($phone_prove_tenants | is-empty) { [] } else { [{name: "PHONE_PROVE_TENANTS", value: $phone_prove_tenants}] })
	} else if $phone_otp != "firebase" {
		error make {msg: "--phone-otp is firebase or broker"}
	} else if ($phone_project | is-empty) { [] } else {
		if ([$phone_api_key $phone_app_id $phone_admit $phone_tenants] | any { is-empty }) {
			error make {msg: "--phone-project needs --phone-api-key, --phone-app-id, --phone-admit and --phone-tenants"}
		}
		[
			{name: "PHONE_PROJECT", value: $phone_project}
			{name: "PHONE_API_KEY", value: $phone_api_key}
			{name: "PHONE_APP_ID", value: $phone_app_id}
			{name: "PHONE_ADMIT", value: $phone_admit}
			{name: "PHONE_TENANTS", value: $phone_tenants}
		]
	}
	let spec = {
		apiVersion: "serving.knative.dev/v1", kind: "Service"
		metadata: {name: $service, labels: {"cloud.googleapis.com/location": $region}, annotations: {"run.googleapis.com/ingress": "all"}}
		spec: {template: {
			metadata: {annotations: {
				"autoscaling.knative.dev/minScale": "0"
				# Its one-time codes live in memory: a code redeemed elsewhere would be unknown.
				"autoscaling.knative.dev/maxScale": "1"
			}}
			spec: {
				serviceAccountName: $sa
				containers: [{
					image: $"($image)@($digest)"
					ports: [{name: "http1", containerPort: 8080}]
					env: ([
						{name: "BROKER_ISSUER", value: $issuer}
						{name: "GOOGLE_CLIENT_ID", value: $google_client_id}
						{name: "BROKER_SECRET", valueFrom: {secretKeyRef: {name: $"($service)-secret", key: $broker_version}}}
						{name: "GOOGLE_CLIENT_SECRET", valueFrom: {secretKeyRef: {name: $google_secret, key: $google_version}}}
					] ++ $phone)
					startupProbe: {httpGet: {path: "/health", port: 8080}, periodSeconds: 1, failureThreshold: 30}
				}]
			}
		}}
	}
	let file = (mktemp -t --suffix .yaml)
	$spec | to yaml | save -f $file
	gc run services replace $file --region $region --project $p | ignore
	rm $file
	gc run services add-iam-policy-binding $service --region $region --project $p --member allUsers --role roles/run.invoker | ignore
	map-domain $domain $service $p $region
	let number = (gc projects describe $p --format "value(projectNumber)" | str trim)
	let address = $"https://($service)-($number).($region).run.app"
	let health = (^curl --silent --output /dev/null --write-out "%{http_code}" --retry 5 --retry-all-errors $"($address)/health")
	if $health != "200" { error make {msg: $"($address)/health answered ($health)"} }
	print $"identity: the broker is live at ($address), its issuer ($issuer)"
	print $"identity: an app signs in through it with issuer ($issuer) and client `origin` \(pronto-identity broker=($issuer)\)"
}
