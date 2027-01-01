package android

import (
	"list"
	"encoding/json"
	"strings"
)

_t: #Host & {app: "emit", mode: "vault"}

// Every rule answers @android alone, so the web verbs never run it.
platforms: [for verb in ["setup", "build", "test", "launch"] for _, r in _t.surface.rules[verb] if r.platform == "android" {verb}] & ["setup", "build", "test", "launch"]
launchNamesDevice: strings.Contains(_t.surface.rules.launch.android.cmds[0].do, "sh android/device.sh") & true
launchInstalls: strings.Contains(_t.surface.rules.launch.android.cmds[2].do, "adb install -r android/app/build/outputs/apk/debug/app-debug.apk") & true
buildsWithMiseGradle: strings.Contains(_t.surface.rules.build.android.cmds[0].do, "run-mise exec -- gradle ") & true
launchStarts: strings.Contains(_t.surface.rules.launch.android.cmds[3].do, "am start -S -n dev.pronto.emit/.MainActivity") & true
// Gradle's backend is named, so an app that disables mise's aqua backend installs what its lockfile holds.
_miseConf: _t.files[".config/mise/conf.d/android.toml"].text
misePins: strings.Contains(_miseConf, "[tools.\"http:gradle\"]\nversion = \"9.6.0\"\n") & strings.Contains(_miseConf, "bin_path = \"gradle-9.6.0/bin\"") & true
miseNoBareGradle: strings.Contains(_miseConf, "\ngradle = ") & false
// Pronto rewrites .say.json whole, so the rules live in the layer above it.
sayRules: strings.Contains(_t.files[".say.yml"].text, "\"platform\": \"android\"") & true
sayJsonIsProntos: [for p, _ in _t.files if p == ".say.json" {p}] & []

// The Kotlin sources land under the id's package path, filled with it.
_engine: _t.files["android/app/src/main/kotlin/dev/pronto/emit/HostEngine.kt"]
enginePackage: strings.HasPrefix(_engine.text, "package dev.pronto.emit\n") & true
appId: strings.Contains(_t.files["android/app/build.gradle.kts"].text, "applicationId = \"dev.pronto.emit\"") & true
noTokenLeft: [for p, f in _t.files if strings.Contains(f.text, "__APP") || strings.Contains(f.text, "__LABEL__") {p}] & []

// The screen and the autofill contract are the app's once written; everything
// else is regenerated. Asked of the two by name, and of the whole set by its count: a struct's
// field order is the engine's (cue 0.18 iterates it another way than 0.16), never the list's.
_seededPaths: ["android/app/src/main/assets/screen.js", "android/app/src/main/assets/autofill.json"]
seeded: [for p in _seededPaths if _t.files[p].seed {p}] & _seededPaths
_seededOnly: len([for p, f in _t.files if f.seed {p}]) & len(_seededPaths)

// Tests land in the id's package beside the sources they test.
testPackage: strings.HasPrefix(_t.files["android/app/src/test/kotlin/dev/pronto/emit/FillTest.kt"].text, "package dev.pronto.emit\n") & true

// The JVM tests' cases are data, exported once per app, in both modes; a Kotlin test holds none of its own.
casesFixture: json.Unmarshal(_t.files["android/app/src/test/resources/android_cases.json"].text).signer[0].want[0] & "dbc1b4c900ffe48d575b5da5c638040125f65db0fe3e24494b76ea986457d986"
casesTerminal: json.Unmarshal(_term.files["android/app/src/test/resources/android_cases.json"].text).unlock.state[1].want & "LOST"
casesLoader: strings.HasPrefix(_term.files["android/app/src/test/kotlin/dev/pronto/emit/Cases.kt"].text, "package dev.pronto.emit\n") & true

// The terminal's storage is always sealed: one Kotlin file holds the store's interface, the one-time adoption of plain preferences and the migration.
sealedKvShips: strings.HasPrefix(_term.files["android/app/src/main/kotlin/dev/pronto/emit/Kv.kt"].text, "package dev.pronto.emit\n") & true

// The autofill service is bound only by the system, and the vault never backs up.
_manifest: _t.files["android/app/src/main/AndroidManifest.xml"].text
fillBound: strings.Contains(_manifest, "android:permission=\"android.permission.BIND_AUTOFILL_SERVICE\"") & true
noBackup: strings.Contains(_manifest, "android:allowBackup=\"false\"") & true
labelled: strings.Contains((#Host & {app: "myvault", label: "MyVault", mode: "vault"}).files["android/app/src/main/AndroidManifest.xml"].text, "android:label=\"MyVault\"") & true

// Android refuses a hyphen in an application id, and an app's name admits one.
idFromHyphen: (#Host & {app: "pass-vault"}).applicationId & "dev.pronto.pass_vault"

// Zero-code Android portability (README.md): the default host owns the
// renderer. Its only app-owned input beyond the web program is configuration.
_term: #Host & {app: "emit", base: "https://emit.example"}
termDefault: _term.mode & "terminal"
termSeedsOnlyTheScenarios: [for p, f in _term.files if f.seed {p}] & ["android/android.json"]
termPreservesWebSources: [for p, _ in _term.files if strings.HasPrefix(p, "shell/") || strings.HasPrefix(p, ".pronto/shell/") || strings.HasPrefix(p, "messages/") || p == "program.cue" {p}] & []
termNoPhoneScreen: [for p, _ in _term.files if strings.HasSuffix(p, "/screen.js") {p}] & []
termNoWebView: [for p, f in _term.files if strings.HasSuffix(p, ".kt") && strings.Contains(f.text, "android.webkit.WebView") {p}] & []
termNoVault: [for p, f in _term.files if strings.HasSuffix(p, "Vault.kt") || strings.HasSuffix(p, "FillService.kt") {p}] & []
termBundlesFirst: strings.Contains(_term.surface.rules.build.android.cmds[0].do, "android/terminal/bundle.ts") & true
termAtThePin: strings.Contains(_term.surface.rules.build.android.cmds[0].do, "run-mise where github:bonisoft3/omnishell") & true
termBase: strings.Contains(_term.files["android/app/build.gradle.kts"].text, "https://emit.example") & true
termNoTokenLeft: [for p, f in _term.files if strings.Contains(f.text, "__APP") || strings.Contains(f.text, "__BASE__") {p}] & []
termDebugOnlyCleartext: strings.Contains(_term.files["android/app/src/main/AndroidManifest.xml"].text, "usesCleartextTraffic") & false
termDriverDebugOnly: strings.Contains(_term.files["android/app/src/release/kotlin/dev/pronto/emit/Driver.kt"].text, "ServerSocket") & false

// integrate@android: the terminal's scenarios on an emulator, only in the terminal mode; the vault has no such rule.
_integrate: _term.surface.rules.integrate.android
integratePlatform: _integrate.platform & "android"
integrateBundlesAndBuildsFirst: strings.Contains(_integrate.cmds[0].do, "android/terminal/bundle.ts") & true
integrateRuns: strings.Contains(_integrate.cmds[len(_integrate.cmds)-1].do, "android/terminal/scenarios.ts dev.pronto.emit $apk $base ...$scenarios") & true
integrateNamesScenarios: strings.Contains(_integrate.cmds[len(_integrate.cmds)-1].do, "open android/android.json | get scenarios") & true
integrateUsesPRONTOBase: strings.Contains(_integrate.cmds[len(_integrate.cmds)-1].do, "$env.PRONTO_BASE? | default \"stack\"") & true
vaultHasNoIntegrate: [for verb, _ in _t.surface.rules if verb == "integrate" {verb}] & []
scenariosSeededEmpty: _term.files["android/android.json"] & {seed: true, text: "{\n  \"scenarios\": []\n}\n"}
scenariosRunnerShips: strings.Contains(_terminal["terminal/scenarios.ts"], "integrate@android's runner") & true
vaultSeedsNoScenarios: [for p, _ in _t.files if p == "android/android.json" {p}] & []

// Sealed storage: the store and its JVM test land in the id's package, the test has junit.
sealedStore: strings.HasPrefix(_term.files["android/app/src/main/kotlin/dev/pronto/emit/SealedStore.kt"].text, "package dev.pronto.emit\n") & true
sealTest: strings.HasPrefix(_term.files["android/app/src/test/kotlin/dev/pronto/emit/SealTest.kt"].text, "package dev.pronto.emit\n") & true
sealTestRuns: strings.Contains(_term.files["android/app/build.gradle.kts"].text, "testImplementation(\"junit:junit:4.13.2\")") & true

// A release's certificates (android.json's signing): the door admits its passkeys and serves its
// Digital Asset Links, beside any other host's; none writes a declaration that says nothing.
_fp: "AB:CD:EF:01:23:45:67:89:AB:CD:EF:01:23:45:67:89:AB:CD:EF:01:23:45:67:89:AB:CD:EF:01:23:45:67:89"
_signed: #Host & {app: "emit", package: "emit", signing: [_fp]}
_signedDecl: _signed.files["android_surface.cue"].text
signedAuth: strings.Contains(_signedDecl, "code: capabilities: auth: android: [\"\(_fp)\"]") & true
signedLinks: strings.Contains(_signedDecl, "_assetlinks: \"dev.pronto.emit\": {relation: [\"delegate_permission/common.get_login_creds\",\"delegate_permission/common.handle_all_urls\"]") & true
signedServes: strings.Contains(_signedDecl, "code: meta: wellKnown: \"assetlinks.json\": text: ") & true
signedNotSeeded: _signed.files["android_surface.cue"].seed & false
unsignedSaysNothing: (#Host & {app: "emit", package: "emit"}).files["android_surface.cue"].text & "// generated by pronto-android from android/host.cue — do not edit\npackage emit\n"
noPackageNoDecl: [for p, _ in _term.files if p == "android_surface.cue" {p}] & []
vaultNoDecl: [for p, _ in (#Host & {app: "emit", mode: "vault", package: "emit"}).files if p == "android_surface.cue" {p}] & []
lowerPrintRefused: [if (#Host & {app: "emit", signing: ["ab:cd"]}).signing == _|_ {"refused"}, "accepted"][0] & "refused"
releasePasskeys: strings.Contains(_term.files["android/app/src/release/kotlin/dev/pronto/emit/Passkeys.kt"].text, "CredentialManager.create(context)") & true
releaseCredentials: strings.Contains(_term.files["android/app/build.gradle.kts"].text, "releaseImplementation(\"androidx.credentials:credentials:1.5.0\")") & true

// A release signed from Secret Manager (android.json's release): the Gradle build signs when the three
// PRONTO_ANDROID_* variables are set and stays unsigned without them, and android/sign-release.sh is
// written, with the project and secret filled, only where the app names where its key lives.
_released: #Host & {app: "emit", release: project: "emit-proj"}
releaseSecretDefault:   _released.release.secret & "android-release-signing"
releaseScript:          strings.Contains(_released.files["android/sign-release.sh"].text, "ANDROID_SIGNING_PROJECT:-emit-proj") & true
releaseScriptSecret:    strings.Contains(_released.files["android/sign-release.sh"].text, "ANDROID_SIGNING_SECRET:-android-release-signing") & true
releaseScriptNotSeeded: _released.files["android/sign-release.sh"].seed & false
releaseNamedSecret: strings.Contains((#Host & {app: "emit", release: {project: "emit-proj", secret: "my-key"}}).files["android/sign-release.sh"].text, "ANDROID_SIGNING_SECRET:-my-key") & true
releaseVaultToo: strings.Contains((#Host & {app: "emit", mode: "vault", release: project: "emit-proj"}).files["android/sign-release.sh"].text, "gcloud secrets versions access latest") & true
releaseNoTokenLeft: [for p, f in _released.files if strings.Contains(f.text, "__RELEASE_") {p}] & []
noReleaseNoScript: [for p, _ in _term.files if p == "android/sign-release.sh" {p}] & []
noReleaseNoScriptVault: [for p, _ in _t.files if p == "android/sign-release.sh" {p}] & []
releaseProjectRefused: [if (#Host & {app: "emit", release: project: "Bad Project"}).release == _|_ {"refused"}, "accepted"][0] & "refused"
releaseSecretRefused: [if (#Host & {app: "emit", release: {project: "emit-proj", secret: "a/b"}}).release == _|_ {"refused"}, "accepted"][0] & "refused"

// A release key in a SOPS file (PRONTO-155's {file, secret}): the script decrypts with tools/secrets/get.sh from the
// repository's root, hands Gradle its arguments without a daemon, prints the fingerprint as assetlinks spells it; the
// gcloud form does the same two things beside its own reading; the two forms are alternatives.
_sops: #Host & {app: "emit", release: {file: "secrets.mac.enc.yaml"}}
_sopsScript: _sops.files["android/sign-release.sh"].text
sopsSecretDefault:  _sops.release.secret & "android-release-signing"
sopsFile:           strings.Contains(_sopsScript, "\"$here/secrets.mac.enc.yaml\" android-release-signing value") & true
sopsFromRoot:       strings.Contains(_sopsScript, "git rev-parse --show-toplevel") & strings.Contains(_sopsScript, "tools/secrets/get.sh") & true
sopsNoGcloud:       strings.Contains(_sopsScript, "gcloud") & false
sopsNoTokenLeft:    [for p, f in _sops.files if strings.Contains(f.text, "__RELEASE_") {p}] & []
sopsNamedSecret:    strings.Contains((#Host & {app: "emit", release: {file: "x.enc.yaml", secret: "my-key"}}).files["android/sign-release.sh"].text, "\"$here/x.enc.yaml\" my-key value") & true
sopsFileRefused:    [if (#Host & {app: "emit", release: file: "../x.yaml"}).release == _|_ {"refused"}, "accepted"][0] & "refused"
sopsAndProjectRefused: [if (#Host & {app: "emit", release: {file: "x.yaml", project: "emit-proj"}}).release == _|_ {"refused"}, "accepted"][0] & "refused"
_gcloudScript: _released.files["android/sign-release.sh"].text
for _s in [_sopsScript, _gcloudScript] {
	signPassesArgs: strings.Contains(_s, "assembleRelease \"$@\")") & strings.Contains(_s, "--no-daemon") & strings.Contains(_s, "sign-release.sh\" \"$@\"") & true
	signCleansOnEveryExit: strings.Contains(_s, "trap 'rm -rf \"$dir\"' EXIT") & strings.Contains(_s, "trap 'exit 129' HUP") & strings.Contains(_s, "trap 'exit 130' INT") & strings.Contains(_s, "trap 'exit 131' QUIT") & strings.Contains(_s, "trap 'exit 143' TERM") & true
	signPrintsUpperColon: strings.Contains(_s, "tr 'a-f' 'A-F'") & strings.Contains(_s, "sed 's/../&:/g; s/:$//'") & true
}

// build@android-release: only where the app names its key; its three inputs are required, never defaulted.
_releaseRule: _sops.surface.rules.build."android-release"
releaseRulePlatform: _releaseRule.platform & "android-release"
releaseRuleChecksFirst: strings.Contains(_releaseRule.cmds[0].do, "PRONTO_ANDROID_RELEASE_BASE PRONTO_ANDROID_VERSION_CODE PRONTO_ANDROID_VERSION_NAME") & strings.Contains(_releaseRule.cmds[0].do, "exit 1") & true
releaseRuleSigns: strings.Contains(_releaseRule.cmds[len(_releaseRule.cmds)-1].do, "sh android/sign-release.sh") & strings.Contains(_releaseRule.cmds[len(_releaseRule.cmds)-1].do, "-PprontoBase=") & true
releaseRuleGcloudToo: (#Host & {app: "emit", release: project: "emit-proj"}).surface.rules.build."android-release".platform & "android-release"
noReleaseNoRule: [for k, _ in _term.surface.rules.build if k == "android-release" {k}] & []
_gradleTerm:           _term.files["android/app/build.gradle.kts"].text
_gradleVault:          _t.files["android/app/build.gradle.kts"].text
gradleSignsOnEnv:      strings.Contains(_gradleTerm, "System.getenv(\"PRONTO_ANDROID_KEYSTORE\")") & strings.Contains(_gradleTerm, "System.getenv(\"PRONTO_ANDROID_KEYSTORE_PASSWORD\")") & strings.Contains(_gradleTerm, "System.getenv(\"PRONTO_ANDROID_KEY_ALIAS\")") & strings.Contains(_gradleTerm, "if (signed) signingConfig = signingConfigs.getByName(\"release\")") & true
gradleVaultSignsOnEnv: strings.Contains(_gradleVault, "if (signed) signingConfig = signingConfigs.getByName(\"release\")") & true

// The unlock (Unlock.kt): asked for in android.json, it reaches the build; asked for by nobody, no
// app is prompted. The unlock's sources ship with the terminal.
termUnlockNone:      _term.unlock & "none"
termUnlockNoneBuilt: strings.Contains(_term.files["android/app/build.gradle.kts"].text, "resValue(\"string\", \"pronto_unlock\", \"none\")") & true
_unlocked: #Host & {app: "emit", base: "https://emit.example", unlock: "biometric"}
termUnlockBiometricBuilt: strings.Contains(_unlocked.files["android/app/build.gradle.kts"].text, "resValue(\"string\", \"pronto_unlock\", \"biometric\")") & true
termUnlockShips: list.SortStrings([for p, _ in _term.files if strings.HasSuffix(p, "/Unlock.kt") || strings.HasSuffix(p, "/UnlockTest.kt") {p}]) & ["android/app/src/main/kotlin/dev/pronto/emit/Unlock.kt", "android/app/src/test/kotlin/dev/pronto/emit/UnlockTest.kt"]

// The terminal's autofill (FillService.kt): asked for in android.json, it ships its service, declares
// it, and seeds the contract; asked for by nobody, the manifest names no service. It needs the unlock.
termFillNone: [for p, _ in _term.files if strings.HasSuffix(p, "/FillService.kt") || strings.HasSuffix(p, "/autofill.json") {p}] & []
termFillNoneDeclared: strings.Contains(_term.files["android/app/src/main/AndroidManifest.xml"].text, "AUTOFILL") & false
_filling: #Host & {app: "emit", base: "https://emit.example", autofill: true}
termFillUnlocks: _filling.unlock & "biometric"
termFillShips: list.SortStrings([for p, _ in _filling.files if strings.HasSuffix(p, "/FillService.kt") || strings.HasSuffix(p, "/FillActivity.kt") || strings.HasSuffix(p, "/autofill_service.xml") || strings.HasSuffix(p, "/fill.xml") {p}]) & ["android/app/src/main/kotlin/dev/pronto/emit/FillActivity.kt", "android/app/src/main/kotlin/dev/pronto/emit/FillService.kt", "android/app/src/main/res/values/fill.xml", "android/app/src/main/res/xml/autofill_service.xml"]
termFillDeclared: strings.Contains(_filling.files["android/app/src/main/AndroidManifest.xml"].text, "android:permission=\"android.permission.BIND_AUTOFILL_SERVICE\"") & strings.Contains(_filling.files["android/app/src/main/AndroidManifest.xml"].text, "android:label=\"emit\"") & true
termFillSeeded: _filling.files["android/app/src/main/assets/autofill.json"].seed & true
termFillWithoutUnlockRefused: [if (#Host & {app: "emit", autofill: true, unlock: "none"}).unlock == _|_ {"refused"}, "accepted"][0] & "refused"

// PRONTO-488: integrate@android takes a build type (debug by default, rehearsal on request); the rehearsal build is the release's
// code signed with the debug key, answering the driver; a release never does; the version is a Gradle property, in both modes.
_integrateBuild: _integrate.cmds[len(_integrate.cmds)-2].do
integrateTakesBuildType: strings.Contains(_integrateBuild, "$env.PRONTO_ANDROID_BUILD? | default \"debug\"") & strings.Contains(_integrateBuild, ":app:assemble(($type | str capitalize))") & true
integrateRunsItsApk: strings.Contains(_integrate.cmds[len(_integrate.cmds)-1].do, "android/app/build/outputs/apk/($type)/app-($type).apk") & true
rehearsalBuild: strings.Contains(_gradleTerm, "create(\"rehearsal\")") & strings.Contains(_gradleTerm, "initWith(getByName(\"release\"))") & strings.Contains(_gradleTerm, "signingConfig = signingConfigs.getByName(\"debug\")") & true
rehearsalDriverOn: strings.Contains(_gradleTerm, "resValue(\"string\", \"pronto_driver\", \"on\")") & true
releaseDriverOff: strings.Contains(_gradleTerm, "resValue(\"string\", \"pronto_driver\", \"off\")") & true
_activity: _term.files["android/app/src/main/kotlin/dev/pronto/emit/MainActivity.kt"].text
activityTakesTheGate: strings.Contains(_term.files["android/app/src/main/kotlin/dev/pronto/emit/TerminalEngine.kt"].text, "getString(R.string.pronto_driver) == \"on\"") & true
scenarioExtrasOnly: strings.Contains(_activity, "intent.takeIf { LaunchPolicy.driven(this) && scenario }") & true
scenarioDriverOnly: strings.Contains(_activity, "if (scenario) Driver.attach") & true
scenarioProtected: strings.Contains(_term.files["android/app/src/debug/AndroidManifest.xml"].text, "android:permission=\"android.permission.DUMP\"") & true
scenarioAbsentFromRelease: strings.Contains(_term.files["android/app/src/main/AndroidManifest.xml"].text, "ScenarioActivity") & false
scenarioLaunch: strings.Contains(_term.surface.rules.launch.android.cmds[4].do, "dev.pronto.emit/.ScenarioActivity") & true
versionFromProperties: strings.Contains(_gradleTerm, "findProperty(\"prontoVersionCode\")") & strings.Contains(_gradleTerm, "findProperty(\"prontoVersionName\")") & strings.Contains(_gradleVault, "findProperty(\"prontoVersionCode\")") & strings.Contains(_gradleVault, "findProperty(\"prontoVersionName\")") & true

// Health Connect (Health.kt): asked for in android.json, the terminal gets the bridge, the read permissions of
// the declared types and history's, the package visibility and the rationale screen; asked for by nobody, nothing.
_healthPaths: ["app/src/main/AndroidManifest.xml", "app/src/main/kotlin/dev/pronto/emit/TerminalEngine.kt", "app/build.gradle.kts"]
healthNoneShips: [for p, _ in _term.files if strings.Contains(p, "/Health") {p}] & []
healthNoneSaysNothing: [for p in _healthPaths if strings.Contains(_term.files["android/\(p)"].text, "HEALTH") || strings.Contains(_term.files["android/\(p)"].text, "health") {p}] & []
_healthy: #Host & {app: "emit", health: {read: ["SleepSession", "Distance"], origins: ["com.example.watch"]}}
_healthyManifest: _healthy.files["android/app/src/main/AndroidManifest.xml"].text
healthShips: list.SortStrings([for p, _ in _healthy.files if strings.Contains(p, "/Health") {p}]) & ["android/app/src/main/kotlin/dev/pronto/emit/Health.kt", "android/app/src/main/kotlin/dev/pronto/emit/HealthJson.kt", "android/app/src/test/kotlin/dev/pronto/emit/HealthTest.kt"]
healthPermissions: strings.Contains(_healthyManifest, "health.READ_SLEEP\"") & strings.Contains(_healthyManifest, "health.READ_DISTANCE\"") & strings.Contains(_healthyManifest, "health.READ_HEALTH_DATA_HISTORY\"") & true
healthOnlyDeclared: strings.Contains(_healthyManifest, "health.READ_HEART_RATE\"") & false
healthRationale: strings.Contains(_healthyManifest, "androidx.health.ACTION_SHOW_PERMISSIONS_RATIONALE") & strings.Contains(_healthyManifest, "android.intent.action.VIEW_PERMISSION_USAGE") & strings.Contains(_healthyManifest, "com.google.android.apps.healthdata") & true
healthBridged: strings.Contains(_healthy.files["android/app/src/main/kotlin/dev/pronto/emit/TerminalEngine.kt"].text, "__native_health") & strings.Contains(_healthy.files["android/app/build.gradle.kts"].text, "connect-client:1.1.0") & true
healthDeclared: strings.Contains(_healthy.files["android/app/src/main/kotlin/dev/pronto/emit/Health.kt"].text, "listOf<String>(\"SleepSession\", \"Distance\")") & strings.Contains(_healthy.files["android/app/src/main/kotlin/dev/pronto/emit/Health.kt"].text, "listOf<String>(\"com.example.watch\")") & true
healthNeedsOrigins: [if (#Host & {app: "emit", health: {read: ["SleepSession"], origins: []}}).health == _|_ {"refused"}, "accepted"][0] & "refused"
healthUnknownTypeRefused: [if (#Host & {app: "emit", health: {read: ["Nope"], origins: ["com.example.watch"]}}).health == _|_ {"refused"}, "accepted"][0] & "refused"

// An app whose module holds bayt builds and tests through android/bayt.cue's targets, once the web program is
// bundled and digested; one without it, and a vault, call Gradle and get no bayt.cue.
_bayted: #Host & {app: "emit", bayt: true}
_baytCmds: {for verb, last in {build: "apk", test: "unit-test"} {(verb): {
	let cmds = _bayted.surface.rules[verb].android.cmds
	bundles: strings.Contains(cmds[0].do, "android/terminal/bundle.ts") & true
	digests: strings.Contains(cmds[1].do, "android/terminal/inputs.ts") & true
	runs:    cmds[2].do & "cd android; bayt-task \(last)"
}}}
baytLaunchInstallsIt: strings.Contains(_bayted.surface.rules.launch.android.cmds[4].do, "adb install -r android/app/build/outputs/apk/debug/app-debug.apk") & true
baytStaysLocal: strings.Count(_bayted.files["android/bayt.cue"].text, "remote: \"none\"") & 2
// Neither target stores what Gradle made of sources that changed under it: both run gradle.ts, which looks for them
// and leaves its marker.
baytRefusesChanged: strings.Count(_bayted.files["android/bayt.cue"].text, "\\(_gradle) :app:") & 2
baytGradleGuards: [for part in ["terminal/gradle.ts", ".gradle/unsure", "info.mtime! > since", "inputs.lock(true)"] if !strings.Contains(_bayted.files["android/bayt.cue"].text+_bayted.files["android/terminal/gradle.ts"].text, part) {part}] & []
noBaytNoProject: [for h in [_term, #Host & {app: "emit", mode: "vault", bayt: true}] for p, _ in h.files if p == "android/bayt.cue" {p}] & []

// android.json's renderer: React Native needs the NDK and draws the terminal only; any other name is refused.
_rn: #Host & {app: "emit", renderer: "react-native"}
rnSetsUpTheNdk: strings.Contains(_rn.surface.rules.setup."android-sdk".cmds[1].do, "\"ndk;27.1.12297006\" \"cmake;3.22.1\"") & true
divkitNeedsNoNdk: strings.Contains(_term.surface.rules.setup."android-sdk".cmds[1].do, "ndk;") & false
rnVaultRefused: [if (#Host & {app: "emit", mode: "vault", renderer: "react-native"}).mode == _|_ {"refused"}, "accepted"][0] & "refused"
rendererRefused: [if (#Host & {app: "emit", renderer: "webview"}).renderer == _|_ {"refused"}, "accepted"][0] & "refused"

// The app's own native code (Bridges.kt): declared in android.json, the build compiles android/bridges/, asks for the
// permissions and takes each library from the one repository named for its group; declared by nobody, nothing.
_bridgePaths: ["settings.gradle.kts", "app/src/main/AndroidManifest.xml", "app/src/main/kotlin/dev/pronto/emit/TerminalEngine.kt", "app/build.gradle.kts"]
bridgeNoneShips: [for p, _ in _term.files if strings.HasSuffix(p, "/Bridges.kt") {p}] & []
bridgeNoneSaysNothing: [for p in _bridgePaths if strings.Contains(_term.files["android/\(p)"].text, "BRIDGE") || strings.Contains(_term.files["android/\(p)"].text, "__native_bridge") || strings.Contains(_term.files["android/\(p)"].text, "../bridges") {p}] & []
bridgeVaultSaysNothing: strings.Contains(_t.files["android/settings.gradle.kts"].text, "BRIDGE") & false
_camera: {permissions: ["android.permission.CAMERA"], dependencies: ["com.example:camera:1.2.3"], repositories: [{url: "https://maven.example.com/sdk", groups: ["com.example"]}]}
_bridging: #Host & {app: "emit", bridges: {camera: _camera & {class: "CameraBridge"}, selfie: _camera & {class: "SelfieBridge"}}}
_bridgingText: {for p in _bridgePaths {(p): _bridging.files["android/\(p)"].text}}
bridgeDeclares: strings.Contains(_bridging.files["android/app/src/main/kotlin/dev/pronto/emit/Bridges.kt"].text, "\"camera\" to Declared(listOf(\"android.permission.CAMERA\"), ::CameraBridge),\n        \"selfie\" to Declared(listOf(\"android.permission.CAMERA\"), ::SelfieBridge),") & true
bridgeSharedOnce: strings.Count(_bridgingText["app/src/main/AndroidManifest.xml"], "android.permission.CAMERA") & strings.Count(_bridgingText["app/build.gradle.kts"], "implementation(\"com.example:camera:1.2.3\")") & strings.Count(_bridgingText["settings.gradle.kts"], "maven(\"https://maven.example.com/sdk\")") & 1
bridgeOnlyItsGroups: strings.Contains(_bridgingText["settings.gradle.kts"], "exclusiveContent {") & strings.Contains(_bridgingText["settings.gradle.kts"], "includeGroupAndSubgroups(\"com.example\")") & true
bridgeSources: strings.Contains(_bridgingText["app/build.gradle.kts"], "kotlin.directories.add(\"../bridges\")") & strings.Contains(_bridgingText["app/src/main/kotlin/dev/pronto/emit/TerminalEngine.kt"], "__native_bridge") & true
bridgeNoTokenLeft: [for p, f in _bridging.files if strings.Contains(f.text, "__BRIDGE") {p}] & []
bridgeCodeIsTheApps: [for p, _ in _bridging.files if strings.HasPrefix(p, "android/bridges/") {p}] & []
bridgeHttpRefused: [if (#Host & {app: "emit", bridges: camera: {class: "C", repositories: [{url: "http://maven.example.com", groups: ["com.example"]}]}}).bridges == _|_ {"refused"}, "accepted"][0] & "refused"
bridgeFloatingRefused: [if (#Host & {app: "emit", bridges: camera: {class: "C", dependencies: ["com.example:camera:+"]}}).bridges == _|_ {"refused"}, "accepted"][0] & "refused"
