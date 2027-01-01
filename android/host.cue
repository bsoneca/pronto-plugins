// The Android host, the native terminal's first plugin (docs/native-terminal.md):
// a QuickJS+SES engine drawing DivKit, with the storage, Keystore and autofill
// bridges the doc names, the `device` tables sealed behind a biometric unlock.
// what an app that targets android needs beside the web terminal. Pronto owns
// .say.json and rewrites it whole, so the host's rules reach an app through
// .say.yml, which sayt reads over it, beside the app's own .say.yaml. The file
// is JSON, which YAML holds, so hosts can merge into it. Not .say.nu: sayt loads
// that with the PATH's own nu, and stops every verb on a machine that has none.
@extern(embed)

package android

import (
	"encoding/json"
	"list"
	"strings"

	"github.com/bsoneca/pronto-plugins/assetlinks"
	"github.com/bsoneca/pronto-plugins/common"
	"github.com/bsoneca/pronto-plugins/native"
)

// The terminal's bundler, which reads the app's shell through pronto/layout.ts (common/layout.ts, written
// beside the android/ folder), whichever layout pronto wrote the app in: its import is the app's path there.
_bundleTs: _ @embed(file="template/terminal/bundle.ts", type=text)

_template: {
	"settings.gradle.kts":                 _ @embed(file="template/settings.gradle.kts", type=text)
	"build.gradle.kts":                    _ @embed(file="template/build.gradle.kts", type=text)
	"gradle.properties":                   _ @embed(file="template/gradle.properties", type=text)
	".gitignore":                          _ @embed(file="template/gitignore", type=text)
	"app/build.gradle.kts":                _ @embed(file="template/app/build.gradle.kts", type=text)
	"app/src/main/AndroidManifest.xml":    _ @embed(file="template/app/src/main/AndroidManifest.xml", type=text)
	"app/src/main/kotlin/HostEngine.kt":   _ @embed(file="template/app/src/main/kotlin/HostEngine.kt", type=text)
	"app/src/main/kotlin/MainActivity.kt": _ @embed(file="template/app/src/main/kotlin/MainActivity.kt", type=text)
	"app/src/main/kotlin/Program.kt":      _ @embed(file="template/app/src/main/kotlin/Program.kt", type=text)
	"app/src/main/kotlin/Vault.kt":        _ @embed(file="template/app/src/main/kotlin/Vault.kt", type=text)
	"app/src/main/kotlin/Fill.kt":         _ @embed(file="template/app/src/main/kotlin/Fill.kt", type=text)
	"app/src/main/kotlin/DeviceLog.kt":    _ @embed(file="template/app/src/main/kotlin/DeviceLog.kt", type=text)
	"app/src/main/kotlin/QuietGlide.kt":   _ @embed(file="template/app/src/main/kotlin/QuietGlide.kt", type=text)
	"app/src/main/kotlin/FillService.kt":  _ @embed(file="template/app/src/main/kotlin/FillService.kt", type=text)
	"app/src/main/kotlin/FillActivity.kt": _ @embed(file="template/app/src/main/kotlin/FillActivity.kt", type=text)
	"app/src/main/res/values/themes.xml":  _ @embed(file="template/app/src/main/res/values/themes.xml", type=text)
	"app/src/main/res/xml/autofill_service.xml": _ @embed(file="template/app/src/main/res/xml/autofill_service.xml", type=text)
	"app/src/main/assets/host.js":         _ @embed(file="template/app/src/main/assets/host.js", type=text)
	"app/src/main/assets/ses.umd.min.js":  native.sources.ses
	"app/src/main/assets/screen.js":       _ @embed(file="template/app/src/main/assets/screen.js", type=text)
	"app/src/main/assets/autofill.json":   _ @embed(file="template/app/src/main/assets/autofill.json", type=text)
	"app/src/test/kotlin/FillTest.kt":     _ @embed(file="template/app/src/test/kotlin/FillTest.kt", type=text)
	"app/src/test/kotlin/AskTest.kt":      _ @embed(file="template/app/src/test/kotlin/AskTest.kt", type=text)
	"app/src/test/kotlin/Cases.kt":        _ @embed(file="template/app/src/test/kotlin/Cases.kt", type=text)
	"device.sh":                           _ @embed(file="template/device.sh", type=text)
	"sign-release.sh":                     _ @embed(file="template/sign-release.sh", type=text)
	// The JVM tests' cases, as data (cases.cue); the Kotlin tests are loops over it.
	"app/src/test/resources/android_cases.json": json.Indent(json.Marshal(_cases), "", "  ") + "\n"
}

// sign-release.sh for an app whose release key is a SOPS file (#Host.release's {file, secret}).
_signSops: _ @embed(file="template/sign-release.sops.sh", type=text)

// Written once and then the app's: pronto does not compile its screens for
// Android yet, so the phone's screen is authored, and which handler answers a
// fill and from which columns is the program's to say.
_seeded: ["app/src/main/assets/screen.js", "app/src/main/assets/autofill.json"]

// The terminal mode's project: omnishell's own interpreter running the app's
// screens, nothing seeded because nothing is the app's to write. Its sources sit
// in android/terminal, bundled by build@android at the app's omnishell pin.
_terminal: {
	"settings.gradle.kts":                 _template["settings.gradle.kts"]
	"build.gradle.kts":                    _template["build.gradle.kts"]
	"gradle.properties":                   _template["gradle.properties"]
	".gitignore":                          _template[".gitignore"]
	"device.sh":                           _template["device.sh"]
	"sign-release.sh":                     _template["sign-release.sh"]
	"app/build.gradle.kts":                _ @embed(file="template/terminal/app/build.gradle.kts", type=text)
	"app/src/main/AndroidManifest.xml":    _ @embed(file="template/terminal/app/src/main/AndroidManifest.xml", type=text)
	"app/src/debug/AndroidManifest.xml":   _ @embed(file="template/terminal/app/src/debug/AndroidManifest.xml", type=text)
	"app/src/main/kotlin/MainActivity.kt": _ @embed(file="template/terminal/app/src/main/kotlin/MainActivity.kt", type=text)
	"app/src/main/kotlin/Fields.kt":         _ @embed(file="template/terminal/app/src/main/kotlin/Fields.kt", type=text)
	"app/src/main/kotlin/Drawn.kt":          _ @embed(file="template/terminal/app/src/main/kotlin/Drawn.kt", type=text)
	"app/src/main/kotlin/Place.kt":          _ @embed(file="template/terminal/app/src/main/kotlin/Place.kt", type=text)
	"app/src/main/kotlin/Sticky.kt":         _ @embed(file="template/terminal/app/src/main/kotlin/Sticky.kt", type=text)
	"app/src/main/kotlin/Screen.kt":         _ @embed(file="template/terminal/app/src/main/kotlin/Screen.kt", type=text)
	"app/src/main/kotlin/TerminalEngine.kt": _ @embed(file="template/terminal/app/src/main/kotlin/TerminalEngine.kt", type=text)
	"app/src/main/kotlin/AudioClips.kt":     _ @embed(file="template/terminal/app/src/main/kotlin/AudioClips.kt", type=text)
	"app/src/main/kotlin/SceneView.kt":      _ @embed(file="template/terminal/app/src/main/kotlin/SceneView.kt", type=text)
	"app/src/main/kotlin/SealedStore.kt":    _ @embed(file="template/terminal/app/src/main/kotlin/SealedStore.kt", type=text)
	"app/src/main/kotlin/Kv.kt":             _ @embed(file="template/terminal/app/src/main/kotlin/Kv.kt", type=text)
	"app/src/test/kotlin/DrawnTest.kt":      _ @embed(file="template/terminal/app/src/test/kotlin/DrawnTest.kt", type=text)
	"app/src/test/kotlin/StickyTest.kt":     _ @embed(file="template/terminal/app/src/test/kotlin/StickyTest.kt", type=text)
	"app/src/test/kotlin/PlaceTest.kt":      _ @embed(file="template/terminal/app/src/test/kotlin/PlaceTest.kt", type=text)
	"app/src/test/kotlin/FieldsTest.kt":     _ @embed(file="template/terminal/app/src/test/kotlin/FieldsTest.kt", type=text)
	"app/src/test/kotlin/SealTest.kt":       _ @embed(file="template/terminal/app/src/test/kotlin/SealTest.kt", type=text)
	"app/src/main/kotlin/Unlock.kt":         _ @embed(file="template/terminal/app/src/main/kotlin/Unlock.kt", type=text)
	"app/src/test/kotlin/UnlockTest.kt":     _ @embed(file="template/terminal/app/src/test/kotlin/UnlockTest.kt", type=text)
	"app/src/test/kotlin/StorageTest.kt":    _ @embed(file="template/terminal/app/src/test/kotlin/StorageTest.kt", type=text)
	"app/src/test/kotlin/OpenTest.kt":       _ @embed(file="template/terminal/app/src/test/kotlin/OpenTest.kt", type=text)
	// The autofill's pure half, the same file as the vault's: the terminal asks the same handler.
	"app/src/main/kotlin/Fill.kt":           _template["app/src/main/kotlin/Fill.kt"]
	"app/src/main/kotlin/DeviceLog.kt":      _template["app/src/main/kotlin/DeviceLog.kt"]
	"app/src/main/kotlin/QuietGlide.kt":     _template["app/src/main/kotlin/QuietGlide.kt"]
	"app/src/test/kotlin/FillTest.kt":       _template["app/src/test/kotlin/FillTest.kt"]
	"app/src/test/kotlin/AskTest.kt":        _template["app/src/test/kotlin/AskTest.kt"]
	"app/src/test/kotlin/Cases.kt":          _template["app/src/test/kotlin/Cases.kt"]
	"app/src/test/resources/android_cases.json": _template["app/src/test/resources/android_cases.json"]
	"app/src/debug/kotlin/Driver.kt":      _ @embed(file="template/terminal/app/src/debug/kotlin/Driver.kt", type=text)
	"app/src/release/kotlin/Driver.kt":    _ @embed(file="template/terminal/app/src/release/kotlin/Driver.kt", type=text)
	"app/src/debug/kotlin/Passkeys.kt":    _ @embed(file="template/terminal/app/src/debug/kotlin/Passkeys.kt", type=text)
	"app/src/release/kotlin/Passkeys.kt":  _ @embed(file="template/terminal/app/src/release/kotlin/Passkeys.kt", type=text)
	"app/src/main/assets/prelude.js":      _ @embed(file="template/terminal/app/src/main/assets/prelude.js", type=text)
	"terminal/bound.js":                   _ @embed(file="template/terminal/bound.js", type=text)
	"app/src/main/res/xml/documents.xml": _ @embed(file="template/terminal/app/src/main/res/xml/documents.xml", type=text)
	"terminal/audio.js":                   _ @embed(file="template/terminal/audio.js", type=text)
	"terminal/blobs.js":                   _ @embed(file="template/terminal/blobs.js", type=text)
	"terminal/session.js":                 _ @embed(file="template/terminal/session.js", type=text)
	"terminal/bridges.js":                 _ @embed(file="template/terminal/bridges.js", type=text)
	"terminal/browser.js":                 _ @embed(file="template/terminal/browser.js", type=text)
	"terminal/bundle.ts":                  strings.Replace(_bundleTs, "../../../common/layout.ts", "../../pronto/layout.ts", 1)
	"terminal/compile.js":                 _ @embed(file="template/terminal/compile.js", type=text)
	"terminal/css.js":                     _ @embed(file="template/terminal/css.js", type=text)
	"terminal/details.js":                 _ @embed(file="template/terminal/details.js", type=text)
	"terminal/display.js":                 _ @embed(file="template/terminal/display.js", type=text)
	"terminal/events.js":                  _ @embed(file="template/terminal/events.js", type=text)
	"terminal/main.js":                    _ @embed(file="template/terminal/main.js", type=text)
	"terminal/passkeys.js":                native.sources.passkeys
	"terminal/scenarios.ts":               _ @embed(file="template/terminal/scenarios.ts", type=text)
	"terminal/emulator.ts":                _ @embed(file="template/terminal/emulator.ts", type=text)
	"terminal/selectors.js":               _ @embed(file="template/terminal/selectors.js", type=text)
	"terminal/images.js":                  _ @embed(file="template/terminal/images.js", type=text)
	"terminal/inputs.ts":                  _ @embed(file="template/terminal/inputs.ts", type=text)
	"terminal/gradle.ts":                  _ @embed(file="template/terminal/gradle.ts", type=text)
	"bayt.cue":                            _ @embed(file="template/terminal/bayt.cue", type=text)
	"terminal/pattern.js":                 _ @embed(file="template/terminal/pattern.js", type=text)
	"terminal/sort.js":                    _ @embed(file="template/terminal/sort.js", type=text)
	"terminal/trust.ts":                   _ @embed(file="template/terminal/trust.ts", type=text)
}

// The terminal's autofill, written only for an app that asks for it (#Host.autofill): the service,
// its activity, and the contract seeded as the vault's is, the app's to point at its own handler.
_terminalFill: {
	"app/src/main/kotlin/FillService.kt":     _ @embed(file="template/terminal/app/src/main/kotlin/FillService.kt", type=text)
	"app/src/main/kotlin/FillActivity.kt":    _ @embed(file="template/terminal/app/src/main/kotlin/FillActivity.kt", type=text)
	"app/src/main/res/values/fill.xml":       _ @embed(file="template/terminal/app/src/main/res/values/fill.xml", type=text)
	"app/src/main/res/xml/autofill_service.xml": _template["app/src/main/res/xml/autofill_service.xml"]
	"app/src/main/assets/autofill.json":      _template["app/src/main/assets/autofill.json"]
}

// What the terminal's manifest declares for it, in place of its <!--__AUTOFILL__--> line.
_fillManifest: """
	        <activity
	            android:name=".FillActivity"
	            android:exported="false"
	            android:excludeFromRecents="true"
	            android:theme="@style/Theme.Pronto.Fill" />
	        <service
	            android:name=".FillService"
	            android:exported="true"
	            android:label="__LABEL__"
	            android:permission="android.permission.BIND_AUTOFILL_SERVICE">
	            <intent-filter>
	                <action android:name="android.service.autofill.AutofillService" />
	            </intent-filter>
	            <meta-data
	                android:name="android.autofill"
	                android:resource="@xml/autofill_service" />
	        </service>

	"""

// Health Connect (Health.kt), written only for an app that asks for it (#Host.health).
_terminalHealth: {
	"app/src/main/kotlin/Health.kt":     _ @embed(file="template/terminal/app/src/main/kotlin/Health.kt", type=text)
	"app/src/main/kotlin/HealthJson.kt": _ @embed(file="template/terminal/app/src/main/kotlin/HealthJson.kt", type=text)
	"app/src/test/kotlin/HealthTest.kt": _ @embed(file="template/terminal/app/src/test/kotlin/HealthTest.kt", type=text)
}

// The record types the bridge reads, each with the Health Connect read permission it needs (Android's
// android.permission.health.*). A type is added here and to HealthJson.kt's two tables.
_healthPermissions: {
	SleepSession:             "READ_SLEEP"
	RestingHeartRate:         "READ_RESTING_HEART_RATE"
	HeartRateVariabilityRmssd: "READ_HEART_RATE_VARIABILITY"
	ExerciseSession:          "READ_EXERCISE"
	HeartRate:                "READ_HEART_RATE"
	Distance:                 "READ_DISTANCE"
}

#HealthRecord: or([for k, _ in _healthPermissions {k}])

// What the terminal's manifest declares for it: Health Connect's package visibility (before Android 14), and the
// screen that says why, which Android needs before it asks (ACTION_SHOW_PERMISSIONS_RATIONALE up to
// Android 13, VIEW_PERMISSION_USAGE from 14).
_healthQueries: """
	    <uses-permission android:name="android.permission.health.READ_HEALTH_DATA_HISTORY" />
	    <queries>
	        <package android:name="com.google.android.apps.healthdata" />
	    </queries>

	"""
_healthManifest: """
	        <activity
	            android:name=".HealthRationaleActivity"
	            android:exported="true">
	            <intent-filter>
	                <action android:name="androidx.health.ACTION_SHOW_PERMISSIONS_RATIONALE" />
	            </intent-filter>
	        </activity>
	        <activity-alias
	            android:name=".HealthPermissionUsageActivity"
	            android:exported="true"
	            android:permission="android.permission.START_VIEW_PERMISSION_USAGE"
	            android:targetActivity=".HealthRationaleActivity">
	            <intent-filter>
	                <action android:name="android.intent.action.VIEW_PERMISSION_USAGE" />
	                <category android:name="android.intent.category.HEALTH_PERMISSIONS" />
	            </intent-filter>
	        </activity-alias>

	"""

// TerminalEngine.kt's bridge, in place of its //__HEALTH__ line.
_healthBridge: """
	        qjs.function("__native_health") { a ->
	            val id = (a[2] as Number).toLong()
	            Health.ask(context, scope, a[0] as String, a[1] as String) { ok, json -> call("__onHealth", "$id", "$ok", JSONObject.quote(json)) }
	            null
	        }

	"""

_healthDependency: """
	    // Health Connect (Health.kt).
	    implementation("androidx.health.connect:connect-client:1.1.0")

	"""

// The app's own native code (Bridges.kt), written only for an app that declares one (#Host.bridges).
_terminalBridges: "app/src/main/kotlin/Bridges.kt": _ @embed(file="template/terminal/app/src/main/kotlin/Bridges.kt", type=text)

// TerminalEngine.kt's bridge to it, in place of its //__BRIDGE__ line.
_bridgeBridge: """
	        val bridges = Bridges(context, scope) { id, kind, json -> call("__onBridge", "$id", JSONObject.quote(kind), JSONObject.quote(json.toString())) }
	        qjs.function("__native_bridge") { a ->
	            bridges.ask(a[0] as String, JSONObject(a[1] as String), (a[2] as Number).toLong())
	            null
	        }

	"""

// The emulator's system image: setup@android installs it and emulator.ts boots it, stated once.
_image: "system-images;android-36;google_apis;arm64-v8a"

// Kotlin sources, main and test, land under the application id's package path.
_kotlin: ["app/src/main/kotlin/", "app/src/test/kotlin/", "app/src/debug/kotlin/", "app/src/release/kotlin/"]

#Host: H={
	// What every native host says: the app, its label, its base, its CUE package, the unlock, the scenarios (native/host.cue).
	native.#Core
	// The application id the verbs install and start: Android refuses a hyphen
	// in one, and an app's name admits it.
	applicationId: *"dev.pronto.\(strings.Replace(H.app, "-", "_", -1))" | string
	applicationId: =~"^[a-z][a-z0-9_]*(\\.[a-z][a-z0-9_]*)+$"
	activity:      *".MainActivity" | string
	// terminal: omnishell's interpreter draws the program's screens, for any app.
	// vault: the app's own screen.js over sealed device tables and autofill.
	mode: *"terminal" | "vault"
	// The SHA-256 fingerprints of the certificates that sign the release (android/android.json's
	// `signing`): the door admits its passkeys and its links open it. None: a release has no passkeys.
	signing: [...assetlinks.#Fingerprint] & list.UniqueItems()
	// Where the release key lives (android/android.json's `release`): either {file, secret}, the SOPS file
	// (by path from android/) and the Secret in it (PRONTO-155), or {project, secret}, the Secret Manager
	// project and secret. Named, android/sign-release.sh is written for that form; none: there is no such script.
	// The unlock is native.#Unlock, from android/android.json's `unlock` (Unlock.kt).
	// Whether the terminal fills other apps' logins (android/android.json's `autofill`, FillService.kt):
	// its handler named in the seeded autofill.json answers which. A fill hands out secrets, so it
	// needs the unlock; the vault mode always fills.
	autofill: *false | bool
	if autofill {
		mode:   "terminal"
		unlock: "biometric"
	}
	// What the terminal may read of Health Connect (android/android.json's `health`, Health.kt): the record types, and the
	// packages whose records it is given (never every app's). None: the app has no bridge, permission or library of it.
	health: *null | {
		read: [#HealthRecord, ...#HealthRecord] & list.UniqueItems()
		origins: [_package, ..._package] & list.UniqueItems()
	}
	if health != null {
		mode: "terminal"
	}
	// The app's own native code, by the name its page opens it with (android/android.json's `bridges`, Bridges.kt): a
	// class in android/bridges/, which a refresh never writes, the permissions asked for as it opens, and the libraries
	// it needs, each at one version. A repository gives only the groups it is named for, and no other gives those.
	bridges: [=~"^[a-z][A-Za-z0-9]*$"]: {
		class: =~"^[A-Z][A-Za-z0-9_]*$"
		permissions:  *[] | ([...=~"^[A-Za-z][A-Za-z0-9_]*(\\.[A-Za-z][A-Za-z0-9_]*)+$"] & list.UniqueItems())
		dependencies: *[] | ([...=~"^[A-Za-z0-9_.-]+:[A-Za-z0-9_.-]+:[0-9][A-Za-z0-9_.-]*$"] & list.UniqueItems())
		repositories: *[] | [...{
			url: =~"^https://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~/-]*)?$"
			groups: [_package, ..._package] & list.UniqueItems()
		}]
	}
	if len(bridges) > 0 {
		mode: "terminal"
	}
	_bridged: {
		on: len(H.bridges) > 0
		// Two bridges may share a permission, a library or a repository: each is declared once.
		permissions: {for _, b in H.bridges for p in b.permissions {(p): true}}
		dependencies: {for _, b in H.bridges for d in b.dependencies {(d): true}}
		repositories: {for _, b in H.bridges for r in b.repositories {(r.url): {for g in r.groups {(g): true}}}}
	}
	_package: =~"^[A-Za-z][A-Za-z0-9_]*(\\.[A-Za-z][A-Za-z0-9_]*)+$"
	_health: {
		on:      H.health != null
		read:    [if H.health != null for t in H.health.read {t}]
		origins: [if H.health != null for o in H.health.origins {o}]
	}
	release: *null | {
		project: =~"^[a-z][a-z0-9-]{4,28}[a-z0-9]$"
		secret:  *"android-release-signing" | =~"^[A-Za-z0-9_-]{1,255}$"
	} | {
		file:   =~"^[A-Za-z0-9_][A-Za-z0-9_./-]*$" & !~"\\.\\."
		secret: *"android-release-signing" | =~"^[A-Za-z0-9_-]{1,255}$"
	}
	_sops:           [if H.release != null for k, _ in H.release if k == "file" {true}, false][0]
	_releaseProject: [if H.release != null for k, v in H.release if k == "project" {v}, ""][0]
	_releaseFile:    [if H.release != null for k, v in H.release if k == "file" {v}, ""][0]
	_releaseSecret:  [if H.release != null for k, v in H.release if k == "secret" {v}, ""][0]

	_header: "generated by pronto-android from android/host.cue — do not edit"
	_signed: len(H.signing) > 0
	// The app's declaration of its Android build: its release certificates reach the door's auth
	// (capabilities.auth.android, the auth service's WEBAUTHN_ANDROID_ORIGINS) and its Digital Asset
	// Links, beside any other host's (assetlinks), so Android lets it use the door's passkeys.
	_surface: strings.Join(list.Concat([[
		"// \(H._header)",
		"package \(H.package)",
	], [if H._signed {"""

		import (
		\(strings.Join([for i in assetlinks.#Imports {"\t\"\(i)\""}], "\n"))
		)

		// The certificates that sign the app's Android release (android/android.json's signing).
		code: capabilities: auth: android: \(json.Marshal(H.signing))

		// Android lets the app use the door's passkeys, and open its links.
		\((assetlinks.#Statement & {package: H.applicationId, relation: [assetlinks.#Credentials, assetlinks.#Links], fingerprints: H.signing}).text)
		\(assetlinks.#Declaration)
		"""}]]), "\n") + "\n"

	_gradle: "cd android; use tools.nu [run-mise]; run-mise exec -- gradle --console=plain"
	_adb:    "use tools.nu [run-mise]; run-mise exec -- sh -c"
	_apk:    "android/app/build/outputs/apk/debug/app-debug.apk"
	// The terminal is bundled at the omnishell the app itself pins.
	_bundle: [
		if H.mode == "terminal" {{do: "use tools.nu [run-mise]; run-mise exec -- deno run -A --no-lock android/terminal/bundle.ts (run-mise where github:bonisoft3/omnishell | str trim)"}},
	]
	// What draws the terminal's cards (android.json): DivKit, or React Native (react-native/apply.cjs puts it in place).
	renderer: *"divkit" | "react-native"
	if renderer == "react-native" {mode: "terminal"}
	_ndk: [if H.renderer == "react-native" {" \"ndk;27.1.12297006\" \"cmake;3.22.1\""}, ""][0]
	// Whether the app's CUE module holds bayt (bin/pronto-android reads it): then the debug APK and the JVM
	// tests are bayt targets (android/bayt.cue), which an unchanged app skips; else Gradle is called each time.
	bayt:  *false | bool
	_bayt: H.bayt && H.mode == "terminal"
	_target: [string]: {use: "./bayt-task.nu", do: string}
	_target: {for t in ["apk", "unit-test"] {(t): do: "cd android; bayt-task \(t)"}}
	_inputs: {do: "use tools.nu [run-mise]; run-mise exec -- deno run -A --no-lock android/terminal/inputs.ts"}
	_digest: list.Concat([H._bundle, [H._inputs]])
	_assemble: [if H._bayt {list.Concat([H._digest, [H._target.apk]])}, list.Concat([H._bundle, [{do: "\(H._gradle) :app:assembleDebug"}]])][0]
	// PRONTO_BASE names a local stack; the emulator reaches the host at 10.0.2.2.
	_startActivity: [if H.mode == "terminal" && H.activity == ".MainActivity" {".ScenarioActivity"}, H.activity][0]
	_startExtras: [if H.mode == "terminal" {"${PRONTO_BASE:+ --es base $PRONTO_BASE}"}, ""][0]

	surface: {
		// Merged by mise beside the app's own config. mise's android-sdk sets
		// ANDROID_HOME to its install, so nothing the build reads is global;
		// Gradle is mise's too, the version AGP 9.4.1 requires. Its backend is named:
		// a bare `gradle` is aqua's in one mise and another's where the app disables
		// aqua, and a locked mise refuses a backend the lockfile does not hold.
		miseConf: """
			[tools]
			java = "temurin-21.0.12+8.0.LTS"
			android-sdk = "23.0"

			[tools."http:gradle"]
			version = "9.6.0"
			url = "https://services.gradle.org/distributions/gradle-{{ version }}-bin.zip"
			bin_path = "gradle-9.6.0/bin"

			"""
		// sayt's loop lowers a platform only on release, so these are the
		// rules themselves, each answering @android alone. The SDK packages are
		// the ones AGP 9.4.1 builds with; sdkmanager has no version for
		// platform-tools, so adb is the channel's on the day setup runs.
		rules: {
			setup: "android-sdk": {
				platform: "android"
				cmds: [
					{do: "use tools.nu [run-mise]; 1..30 | each { \"y\" } | str join \"\\n\" | run-mise exec -- sdkmanager --licenses | ignore"},
					{do: "use tools.nu [run-mise]; let extra = (if $nu.os-info.name == \"macos\" { [\"emulator\" \"\(_image)\"] } else { [] }); run-mise exec -- sdkmanager --install \"platform-tools\" \"platforms;android-36\" \"build-tools;36.0.0\"\(H._ndk) ...$extra"},
				]
			}
			build: android: {
				platform: "android"
				cmds: H._assemble
			}
			test: android: {
				platform: "android"
				cmds: [if H._bayt {list.Concat([H._digest, [H._target."unit-test"]])}, [{do: "\(H._gradle) :app:testDebugUnitTest"}]][0]
			}
			launch: android: {
				platform: "android"
				// Before the build, so a wrong device costs no wait.
				cmds: list.Concat([[{do: "\(H._adb) \"sh android/device.sh\""}], H._assemble, [
					{do: "\(H._adb) \"$ANDROID_HOME/platform-tools/adb install -r \(H._apk)\""},
					{do: "\(H._adb) \"$ANDROID_HOME/platform-tools/adb shell am start -S -n \(H.applicationId)/\(H._startActivity)\(H._startExtras)\""},
				]])
			}
			// The release APK, signed with the app's release key (sign-release.sh, android/android.json's `release`):
			// its address, versionCode and versionName are required inputs, never defaults. Prints the signer's
			// SHA-256, the value android.json's `signing` lists. Heavy: run it under tests/slot.ts.
			if H.release != null {
				build: "android-release": {
					platform: "android-release"
					cmds: list.Concat([[
						{do: "let need = [PRONTO_ANDROID_RELEASE_BASE PRONTO_ANDROID_VERSION_CODE PRONTO_ANDROID_VERSION_NAME]; let missing = ($need | where {|v| ($env | get --optional $v | default \"\") == \"\"}); if ($missing | is-not-empty) { print -e $\"build@android-release needs: ($missing | str join ' ')\"; exit 1 }"},
					], H._bundle, [
						{do: "sh android/sign-release.sh $\"-PprontoBase=($env.PRONTO_ANDROID_RELEASE_BASE)\" $\"-PprontoVersionCode=($env.PRONTO_ANDROID_VERSION_CODE)\" $\"-PprontoVersionName=($env.PRONTO_ANDROID_VERSION_NAME)\""},
					]])
				}
			}
			// The phone's acceptance: the app's CUE scenarios (named in android/android.json) run on the
			// emulator through real touches (android/terminal/scenarios.ts). Against PRONTO_BASE when it
			// names a stack that is up, else against one it brings up on a slot (tests/slot.ts launch,
			// weight 1) and takes down after. No scenarios named is a failure, never a pass. PRONTO_ANDROID_EMULATOR=1 starts its own
			// headless emulator for the run (android/terminal/emulator.ts) and ends it after.
			if H.mode == "terminal" {
				integrate: android: {
					platform: "android"
					// PRONTO_ANDROID_BUILD names the build type the scenarios run on (PRONTO-488): `debug` by default, `rehearsal` on request,
					// the release's code with the debug key and the driver on.
					cmds: list.Concat([H._bundle, [
						{do: "let type = ($env.PRONTO_ANDROID_BUILD? | default \"debug\"); \(H._gradle) $\":app:assemble(($type | str capitalize))\""},
						{do: "use tools.nu [run-mise]; let type = ($env.PRONTO_ANDROID_BUILD? | default \"debug\"); let apk = $\"android/app/build/outputs/apk/($type)/app-($type).apk\"; let scenarios = (open android/android.json | get scenarios); let base = ($env.PRONTO_BASE? | default \"stack\"); let emulate = (if ($env.PRONTO_ANDROID_EMULATOR? | default \"\") != \"1\" { [] } else { [deno run -A --no-lock android/terminal/emulator.ts \"\(_image)\" \"--\"] }); run-mise exec -- ...$emulate deno run -A --no-lock android/terminal/scenarios.ts \(H.applicationId) $apk $base ...$scenarios"},
					]])
				}
			}
		}
	}

	// What an app holds, by path from its root: sayt merges the say file with
	// pronto's .say.yaml, mise the drop-in with the app's own config, and the
	// Gradle project under android/ takes the program's shell/ as its assets.
	// A seeded file is written only where none exists.
	files: {
		".say.yml": {
			seed:  false
			merge: true
			text:  json.Indent(json.Marshal({say: {for verb, rs in H.surface.rules {(verb): rulemap: rs}}}), "", "  ") + "\n"
		}
		".config/mise/conf.d/android.toml": {seed: false, text: H.surface.miseConf}
		// The scenario files integrate@android runs, by path from the app's root; the app's to fill.
		if H.mode == "terminal" {
			"android/android.json": {seed: true, text: H.configSeed}
		}
		if H.mode == "terminal" {
			"pronto/layout.ts": {seed: false, text: common.layoutTs}
		}
		if H.mode == "terminal" && H.package != "" {
			"android_surface.cue": {seed: false, text: H._surface}
		}
		for path, tmpl in [if H.mode == "terminal" {{_terminal, if H.autofill {_terminalFill}, if H._health.on {_terminalHealth}, if H._bridged.on {_terminalBridges}}}, _template][0] if path != "sign-release.sh" || H.release != null if path != "bayt.cue" || H._bayt {
			let source = [if path == "sign-release.sh" && H._sops {_signSops}, tmpl][0]
			let permissions = strings.Join([for t in H._health.read {"    <uses-permission android:name=\"android.permission.health.\(_healthPermissions[t])\" />\n"}], "")
			let bridged = strings.Replace(strings.Replace(strings.Replace(strings.Replace(strings.Replace(strings.Replace(source,
				"<!--__BRIDGE_PERMISSIONS__-->\n", strings.Join([for p, _ in H._bridged.permissions {"    <uses-permission android:name=\"\(p)\" />\n"}], ""), -1),
				"//__BRIDGE__\n", [if H._bridged.on {_bridgeBridge}, ""][0], -1),
				"//__BRIDGES__\n", strings.Join([for n, b in H.bridges {"        \"\(n)\" to Declared(listOf(\(strings.Join([for p in b.permissions {"\"\(p)\""}], ", "))), ::\(b.class)),\n"}], ""), -1),
				"//__BRIDGE_SOURCES__\n", [if H._bridged.on {"            // The app's own native code (android.json's `bridges`).\n            kotlin.directories.add(\"../bridges\")\n"}, ""][0], -1),
				"//__BRIDGE_DEPENDENCIES__\n", strings.Join([for d, _ in H._bridged.dependencies {"    implementation(\"\(d)\")\n"}], ""), -1),
				"//__BRIDGE_REPOSITORIES__\n", strings.Join([for u, gs in H._bridged.repositories {"        exclusiveContent {\n            forRepository { maven(\"\(u)\") }\n            filter {\(strings.Join([for g, _ in gs {" includeGroupAndSubgroups(\"\(g)\")"}], ";")) }\n        }\n"}], ""), -1)
			let healthy = strings.Replace(strings.Replace(strings.Replace(strings.Replace(strings.Replace(strings.Replace(bridged,
				"<!--__HEALTH_PERMISSIONS__-->\n", [if H._health.on {permissions + _healthQueries}, ""][0], -1),
				"<!--__HEALTH__-->\n", [if H._health.on {_healthManifest}, ""][0], -1),
				"//__HEALTH__\n", [if H._health.on {_healthBridge}, ""][0], -1),
				"//__HEALTH_DEPENDENCY__\n", [if H._health.on {_healthDependency}, ""][0], -1),
				"__HEALTH_READ__", strings.Join([for t in H._health.read {"\"\(t)\""}], ", "), -1),
				"__HEALTH_ORIGINS__", strings.Join([for o in H._health.origins {"\"\(o)\""}], ", "), -1)
			let filled = strings.Replace(strings.Replace(strings.Replace(strings.Replace(strings.Replace(strings.Replace(strings.Replace(strings.Replace(strings.Replace(healthy, "<!--__AUTOFILL__-->\n", [if H.autofill {_fillManifest}, ""][0], -1), "__RELEASE_PROJECT__", H._releaseProject, -1), "__RELEASE_FILE__", H._releaseFile, -1), "__RELEASE_SECRET__", H._releaseSecret, -1), "__APPLICATION_ID__", H.applicationId, -1), "__APP__", H.app, -1), "__LABEL__", H.label, -1), "__BASE__", H.base, -1), "__UNLOCK__", H.unlock, -1)
			let dest = [
				for k in _kotlin if strings.HasPrefix(path, k) {"\(k)\(strings.Replace(H.applicationId, ".", "/", -1))/\(strings.TrimPrefix(path, k))"},
				path,
			][0]
			"android/\(dest)": {
				seed: [for s in _seeded if s == path {true}, false][0]
				text: filled
			}
		}
	}
}
