---
name: pronto-android
description: "Adds or refreshes a native Android host for a Pronto app using the existing Mecha screens and handlers. Use when porting a Pronto app to Android, building its APK or running it on a phone."
---

# pronto-android

Follow the [zero-code Android portability contract](../../android/README.md#zero-code-android-portability-contract). The default terminal renders the web program in DivKit and runs its handlers in QuickJS. Keep the web views and behavior as the single source. Never create `android/app/src/main/assets/screen.js`: its presence selects legacy vault mode. If it already exists, preserve that mode and the app's `screen.js` and `autofill.json` on refresh.

## Generate or refresh

Start with a bootstrapped Pronto app whose web checks pass. Install the plugin toolchain once with `./saytw --script tools.nu mise install` in `${CLAUDE_PLUGIN_ROOT}`. From the app root run:

```sh
${CLAUDE_PLUGIN_ROOT}/bin/pronto-android .
./saytw --script tools.nu mise trust .config/mise/conf.d/android.toml
./saytw --script tools.nu mise lock
./saytw --script tools.nu nu -c 'with-env {MISE_LOCKED: "0"} { ^mise install }'
./saytw setup@android
./saytw build@android
```

`bin/pronto-android <app-dir> [name] [label] [base-url]` defaults to the directory name. Supply the name when it differs from `meta.name`. The generator owns the Gradle project, Kotlin, runtime, toolchain and `@android` rules. Terminal configuration belongs in `android/android.json`, which survives refresh.

## Verify a journey

Check that generation left the web sources unchanged. Run `./saytw launch@android` on an unlocked test device. With scenarios configured in `android/android.json`, run `./saytw integrate@android` on an isolated emulator. Compare the same actions and visible results with the web app, including a state change. A build or an empty scenario list cannot prove the journey.

For a mismatch, inspect `adb logcat -s pronto` and reduce the failure to a shared host test. Fix the plugin and regenerate the host. If a capability is missing, report which interaction it blocks. Identify any [specialized renderer binding](../../android/README.md#hatches) separately before calling a port zero-code.
