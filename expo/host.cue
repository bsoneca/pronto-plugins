@extern(embed)

package expo

import (
	"encoding/json"
	"strings"
	"github.com/bsoneca/pronto-plugins/android"
)

_template: {
	".gitignore":                                                                         _ @embed(file="template/ignore.txt", type=text)
	"app.json":                                                                           _ @embed(file="template/app.json", type=text)
	"package.json":                                                                       _ @embed(file="template/package.json", type=text)
	"package-lock.json":                                                                  _ @embed(file="template/package-lock.json", type=text)
	"index.js":                                                                           _ @embed(file="template/index.js", type=text)
	"withTerminalKotlin.js":                                                              _ @embed(file="template/withTerminalKotlin.js", type=text)
	"modules/terminal/expo-module.config.json":                                           _ @embed(file="template/modules/terminal/expo-module.config.json", type=text)
	"modules/terminal/ios/ProntoTerminal.podspec":                                        _ @embed(file="template/modules/terminal/ios/ProntoTerminal.podspec", type=text)
	"modules/terminal/ios/ProntoTerminalModule.swift":                                    _ @embed(file="template/modules/terminal/ios/ProntoTerminalModule.swift", type=text)
	"modules/terminal/android/build.gradle":                                              _ @embed(file="template/modules/terminal/android/build.gradle", type=text)
	"modules/terminal/android/terminal/trust.ts":                                         _ @embed(file="template/modules/terminal/android/trust.ts", type=text)
	"modules/terminal/android/src/main/AndroidManifest.xml":                              _ @embed(file="template/modules/terminal/android/src/main/AndroidManifest.xml", type=text)
	"modules/terminal/android/src/main/java/dev/pronto/terminal/ProntoTerminalModule.kt": _ @embed(file="template/modules/terminal/android/src/main/java/dev/pronto/terminal/ProntoTerminalModule.kt", type=text)
}

#Host: H={
	app: =~"^[a-z][a-z0-9-]*$"
	_android: android.#Host & {app: H.app, applicationId: "dev.pronto.terminal"}
	_module: "expo/modules/terminal/android"
	_generate: {use: "./bayt-task.nu", do: "bayt-task generate"}
	_exec:   "use tools.nu [run-mise]; $env.OMNISHELL_DIR = (run-mise where github:bonisoft3/omnishell | str trim); $env.NODE_ENV = 'development'; cd expo; run-mise exec -- "
	_gradle: _exec + "./android/gradlew -p android --console=plain "
	surface: {
		// Expo prebuild supplies its own compatible Gradle wrapper.
		miseConf: """
			[tools]
			java = "temurin-21.0.12+8.0.LTS"
			android-sdk = "23.0"
			node = "24.22.0"

			"""
		rules: {
			setup: expo: {platform: "expo", cmds: [
				{do: "use tools.nu [run-mise]; run-mise lock java android-sdk node; run-mise install"},
				{do: "use tools.nu [run-mise]; run-mise exec -- sdkmanager --install 'platform-tools' 'platforms;android-36' 'build-tools;36.0.0' 'ndk;27.1.12297006' 'cmake;3.22.1'"},
				{do: H._exec + "npm ci"},
				{do: H._exec + "npm exec -- expo prebuild --platform android --no-install"},
			]}
			build: expo: {platform: "expo", cmds: [H._generate, {do: H._gradle + ":app:assembleDebug"}]}
			test: expo: {platform: "expo", cmds: [H._generate, {do: H._gradle + ":terminal:testDebugUnitTest"}]}
			// The .ts files belong to Deno's native bundler, not Metro's JS app.
			launch: expo: {platform: "expo", cmds: [H._generate, {do: H._exec + "env EXPO_NO_TYPESCRIPT_SETUP=1 npm run android"}]}
		}
	}
	files: {
		".say.json": {seed: false, merge: true, text: json.Indent(json.Marshal({say: {for verb, rs in H.surface.rules {(verb): rulemap: rs}}}), "", "  ") + "\n"}
		".config/mise/conf.d/expo.toml": {seed: false, text: H.surface.miseConf}
		for path, source in _template {
			"expo/\(path)": {seed: false, text: strings.Replace(strings.Replace(source, "__APP__", H.app, -1), "__PACKAGE__", strings.Replace(H.app, "-", "_", -1), -1)}
		}

		// Reuse the terminal's rendered sources, never its Activity or debug credentials.
		for path, file in H._android.files if (strings.HasPrefix(path, "android/terminal/") && strings.HasSuffix(path, ".js")) || path == "android/terminal/bundle.ts" {
			"\(H._module)/\(strings.TrimPrefix(path, "android/"))": file
		}
		"\(H._module)/pronto/layout.ts":           H._android.files["pronto/layout.ts"]
		"\(H._module)/src/main/assets/prelude.js": H._android.files["android/app/src/main/assets/prelude.js"]
		for name in ["TerminalEngine", "Kv", "SealedStore", "Unlock", "Passkeys"] {
			let variant = [if name == "Passkeys" {"release"}, "main"][0]
			"\(H._module)/src/main/java/dev/pronto/terminal/\(name).kt": H._android.files["android/app/src/\(variant)/kotlin/dev/pronto/terminal/\(name).kt"]
		}
		for name in ["Cases", "SealTest", "StorageTest", "UnlockTest"] {
			"\(H._module)/src/test/java/dev/pronto/terminal/\(name).kt": H._android.files["android/app/src/test/kotlin/dev/pronto/terminal/\(name).kt"]
		}
		"\(H._module)/src/test/resources/android_cases.json": H._android.files["android/app/src/test/resources/android_cases.json"]
	}
}
