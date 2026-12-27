package errors

import (
	"list"
	"strings"
)

// The spec as an app writes it, and what it gives the generate step.
_e: #Errors & {project: 1, key: "921d1ab3ed184f91867663937ab0002f", upstream: "https://errors.example.com"}
outFiles: list.SortStrings([for f, _ in _e.out {f}]) & ["errors.loader.json", "errors.scenarios.json", "errors.sourcemaps.json"]
loaderSettings: _e.out["errors.loader.json"] & {project: 1, key: "921d1ab3ed184f91867663937ab0002f", prefix: "/e", flag: "error_tracking", detailFlag: ""}
// An app that has written nothing is inert: no project, no key.
_blank: #Errors
blankIsInert: _blank.out["errors.loader.json"] & {project: 0, key: ""}
// …and sends no maps: no bundles, no slug.
blankSendsNoMaps: _blank.out["errors.sourcemaps.json"] & {files: [], slug: "", org: "pronto"}
_m: #Errors & {slug: "my-app", sourcemaps: {files: ["shell/hatches/game/game.js"], build: "nu hatch/hatch.nu maps", token: "ssh n cat"}}
mapsSettings: _m.out["errors.sourcemaps.json"] & {upstream: "https://errors.invalid", org: "pronto", slug: "my-app", files: ["shell/hatches/game/game.js"], build: "nu hatch/hatch.nu maps", token: "ssh n cat"}

// A server names where the reports and the maps' token come from, and what `metal <app-dir>` installs.
_s: #Errors & {project: 3, key: "921d1ab3ed184f91867663937ab0002f", slug: "my-app", server: {ssh: "ops@203.0.113.7", kubeconfig: "/etc/k.yaml", domain: "errors.example.com"}, scenarios: {accepts: ["accept-errors"], tester: "Tess"}}
serverUpstream: _s.out["errors.sourcemaps.json"].upstream & "https://errors.example.com"
serverToken:    _s.out["errors.sourcemaps.json"].token & "ssh -o BatchMode=yes ops@203.0.113.7 'KUBECONFIG=/etc/k.yaml kubectl get secret upload -n errors -o jsonpath={.data.token} | base64 -d'"
serverMetal:    _s.metal & {ssh: "ops@203.0.113.7", kubeconfig: "/etc/k.yaml", domain: "errors.example.com", namespace: "errors", projects: ["my-app"]}
// A token written by hand still wins.
_t:          #Errors & {server: {ssh: "ops@203.0.113.7", kubeconfig: "/etc/k.yaml", domain: "errors.example.com"}, sourcemaps: token: "cat token"}
tokenByHand: _t.out["errors.sourcemaps.json"].token & "cat token"
// No server: nothing for metal to read.
noServerNoMetal: (_e.metal == _|_) & true

// With a project and a key the plugin writes its scenarios: the stand-in's, and the tester's in production.
_sc:            _s.out["errors.scenarios.json"]
scenarioNames:  list.SortStrings([for n, _ in _sc {n}]) & ["error_tracking", "error_tracking_tester"]
scenarioFlag:   _sc.error_tracking.flags & ["error_tracking"]
scenarioAccept: _sc.error_tracking_tester.accepts & ["accept-errors"]
scenarioTo:     _sc.error_tracking.steps[1].response.to & "/e/api/3/envelope/"
scenarioNever:  _sc.error_tracking.steps[3].never & "errors.example.com"
testerOnly:     _sc.error_tracking_tester.production & true
testerName:     _sc.error_tracking_tester.actors.tess.name & "Tess"
gatedSteps: [for _, sc in _sc for step in sc.steps {step.flag}] & list.Repeat(["error_tracking"], 8)

// Retiring the gate keeps both envelope checks, without flag requirements on either the case or its steps.
_always: _s & {flag: ""}
_reports: _always.out["errors.scenarios.json"]
alwaysLoader: _always.out["errors.loader.json"].flag & ""
alwaysNames: list.SortStrings([for n, _ in _reports {n}]) & ["error_reports", "error_reports_tester"]
alwaysFlags: [for _, sc in _reports if sc.flags != _|_ {sc.flags}] & []
alwaysStepFlags: [for _, sc in _reports for step in sc.steps if step.flag != _|_ {step.flag}] & []
alwaysLocal: _reports.error_reports.steps[1].response.to & "/e/api/3/envelope/"
alwaysTester: _reports.error_reports_tester.steps[3].response.to & "/e/api/3/envelope/"
// …and none while the app is inert.
blankNoScenarios: (_blank.out["errors.scenarios.json"] == _|_) & true
// Each frame names its file as GlitchTip matches a source map's bundle to it, and the event the bundles' debug IDs.
reporterAbsPath:  strings.Contains(_reporter, "abs_path: file,") & true
reporterDebugIds: strings.Contains(_reporter, "debug_meta: { images: debugImages(stacktrace) },") & true

// The reporter: a host-DOM hatch answers every mount with its cleanup, on the early exit too.
_h: #Host & {package: "shop"}
_reporter:     _h.files["shell/hatches/errors/errors.js"].text
reporterInert: strings.Contains(_reporter, "if (started || !config.project || !config.key) return nothing;") & true
reporterEnds:  strings.Contains(_reporter, "\treturn nothing;\n}") & true
// It reports uncaught errors and failed loads (capture phase), and unhandled rejections.
reporterErrors:  strings.Contains(_reporter, "addEventListener(\"error\", onError, true);") & true
reporterRejects: strings.Contains(_reporter, "addEventListener(\"unhandledrejection\", onRejection);") & true
reporterLoads:   strings.Contains(_reporter, "new Set([\"script\", \"link\", \"img\"])") & true
// A screen that fails to open ends its navigation in navigateerror (a cancelled one in an AbortError, no failure); with no Navigation API the page's rejection sees it.
reporterNavigate: strings.Contains(_reporter, "globalThis.navigation?.addEventListener(\"navigateerror\", onNavigateError);") & true
reporterAborts:   strings.Contains(_reporter, "if (e.error?.name !== \"AbortError\") reportOpen(e.error);") & true
// To the page's own origin, as a Sentry envelope, keeping alive, with no cookie.
reporterOrigin:    strings.Contains(_reporter, "fetch(`${config.prefix}/api/${config.project}/envelope/?sentry_key=${config.key}&sentry_version=7`") & true
reporterKeepalive: strings.Contains(_reporter, "keepalive: true,\n\t\tcredentials: \"omit\",") & true
// Only while the flag answers true, asked over OFREP on the page's own origin; what comes first is held.
reporterFlag:   strings.Contains(_reporter, "fetch(`/ofrep/v1/evaluate/flags/${flag}`") & true
reporterOnTrue: strings.Contains(_reporter, "(await res.json())?.value === true") & true
reporterHolds:  strings.Contains(_reporter, "if (state === \"pending\") held.push(e);") & true
reporterDrops:  strings.Contains(_reporter, "held = [];") & true
// What it sends: the page's origin alone (a path keeps what is not an id, and an invite code can be a word), the release, no user.
reporterPath:     strings.Contains(_reporter, "request: { url: location.origin },") & true
reporterNoPath:   strings.Contains(_reporter, "location.pathname") & false
reporterRelease:  strings.Contains(_reporter, "getElementById(\"pronto-assets\")") & true
reporterNoUser:   strings.Contains(_reporter, "user:") & false
reporterNoCookie: strings.Contains(_reporter, "document.cookie") & false
// Its limits: once a message, twenty events.
reporterOnce:   strings.Contains(_reporter, "if (seen.has(key)) return;") & true
reporterTwenty: strings.Contains(_reporter, "const MAX_EVENTS = 20;") & true

// The host's files, and the door's seat for the stand-in.
hostFiles: list.SortStrings([for f, _ in _h.files {f}]) & [
	"errors/errors.nu",
	"errors/sourcemaps.ts",
	"errors/standin.ts",
	"errors_hatch.cue",
	"errors_plugin.cue",
	"errors_spec.cue",
	"pronto/errors.cue",
	"pronto/exports.nu",
	"pronto/layout.nu",
	"shell/hatches/errors/config.js",
	"shell/hatches/errors/errors.js",
]
specSeeded:       _h.files["errors_spec.cue"].seed & true
configSeeded:     _h.files["shell/hatches/errors/config.js"].seed & true
schemaInPackage:  strings.Contains(_h.files["errors_plugin.cue"].text, "\npackage shop\n") & true
standinHatch:     strings.Contains(_h.files["errors_hatch.cue"].text, "code: capabilities: hatches: \"errors-glitchtip\": {") & true
standinPeer:      strings.Contains(_h.files["errors_hatch.cue"].text, "PRONTO_UPSTREAM_ERRORS: {peer: \"errors\", port: \"http\"}") & true
writeAfterEmbeds: strings.Contains(_h.files["pronto/errors.cue"].text, "\"errors-write\": {\"priority\":0") & true
routeAfterWriter: strings.Contains(_h.files["pronto/errors.cue"].text, "\"priority\":3") & true
routeFromExports: strings.Contains(_h.files["pronto/errors.cue"].text, "exports of errors") & true
writeFromExports: strings.Contains(_h.files["pronto/errors.cue"].text, "(exports of errors | from json).out | to json | errors write") & true
writeNoOwnExport: !strings.Contains(_h.files["pronto/errors.cue"].text, "cue export") & true

// Once it knows whether it reports, it says so on the page (<html data-errors="on|off">), which a check waits for.
reporterMarks: strings.Contains(_reporter, "document.documentElement.dataset.errors = on ? \"on\" : \"off\";") & true

// The detail flag: unnamed, an error leaves as its name alone and no scenario is written for it; named, the
// loader carries it and the reporter asks it as it asks its own, and the flag has its scenario and its
// production check beside the reporter's.
_d: #Errors & {project: 1, key: "921d1ab3ed184f91867663937ab0002f", detailFlag: "error_detail", scenarios: {accepts: ["accept-error-tracking"], tester: "Tester"}}
detailLoader:    _d.out["errors.loader.json"] & {detailFlag: "error_detail"}
detailScenario:  _d.out["errors.scenarios.json"].error_detail.flags & ["error_detail"]
detailProduction: _d.out["errors.scenarios.json"].error_detail_tester.production & true
detailUnnamed:   list.SortStrings([for k, _ in _e.out["errors.scenarios.json"] {k}]) & ["error_tracking", "error_tracking_tester"]
detailNamed:     list.SortStrings([for k, _ in _d.out["errors.scenarios.json"] {k}]) & ["error_detail", "error_detail_tester", "error_tracking", "error_tracking_tester"]
reporterDetail:  strings.Contains(_reporter, "detailState(config.detailFlag).then((state) => {") & strings.Contains(_reporter, "globalThis.__prontoErrorDetail = state === \"on\";") & true
reporterDetailReady: strings.Contains(_reporter, "document.documentElement.dataset.errorDetail = state;") & true

_objects: _d & {objectDetailFlag: "object_error_detail"}
objectDetailLoader: _objects.out["errors.loader.json"].objectDetailFlag & "object_error_detail"
objectDetailUnnamed: _d.out["errors.loader.json"].objectDetailFlag == _|_ & true
reporterObjectDetail: strings.Contains(_reporter, "flagOn(config.objectDetailFlag)") & strings.Contains(_reporter, "globalThis.__prontoObjectErrorDetail = detail;") & true

// The door's Caddyfile is read through pronto/layout.nu, which sits beside exports.nu in the app: the step's import is rewritten from the source's path to the app's.
layoutShipped: strings.Contains(_h.files["pronto/layout.nu"].text, "export def caddyfile [") & true
layoutImported: strings.Contains(_h.files["errors/errors.nu"].text, "use ../pronto/layout.nu\n") & true
layoutNotSourcePath: !strings.Contains(_h.files["errors/errors.nu"].text, "common/layout.nu") & true
