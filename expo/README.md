# Expo terminal

This development app runs [hello-android](../examples/hello-android/program.cue)
in one native Fabric view. React Native mounts the view and handles exit and
error events. Only DivKit draws screens. The `asset://hello-android/` URI
selects a route inside the packaged program, never a remote script.

## Run on Android

Use Node 22.13+ with npm, Deno 2 with `deno bundle`, JDK 21, Android SDK 36
and an emulator or phone (API 26+). Set `JAVA_HOME` and `ANDROID_HOME`.
Use the Omnishell release pinned in [mise.lock](../examples/hello-android/mise.lock).
Gradle looks in `~/.local/share/mise/installs/github-bonisoft3-omnishell/`.
For another installation, set `OMNISHELL_DIR` to the release directory containing
`interpreter/`. From `expo/`:

```sh
npm ci
npm run android
```

Expo Go lacks this native module. Expo generates `android/` and `ios/` locally.
After changing a config plugin, rerun `npx expo prebuild --clean`.

Tap + twice, then −. The counter should go from 0 to 2 to 1. Backgrounding
and resuming keeps 1. Force-stopping and relaunching starts a new tab at 0,
as the program declares. Android Back exits at the root.

## What the native view shares

[Gradle](modules/terminal/android/build.gradle) packages the example's emitted
`shell/` and messages with the [Android terminal](../android/template/terminal).
It excludes the example's standalone activity and hand-authored `screen.js`.
QuickJS evaluates `prelude.js` (console and Iterator repair), the pinned SES
distribution, then the bundle. `browser.js` supplies URL, URLSearchParams,
text codecs, microtasks, timers and ICU-backed Intl before Omnishell imports
`jessie.js`. Omnishell locks down the realm and evaluates the original
`count.js` in a compartment. `display.js` sends DivKit cards to Kotlin and
routes native actions back into the interpreter.

The engine uses [sealed SQLite storage](../android/README.md#sealed-storage)
for device collections through the existing key-value bridge. It needs neither
PGlite nor WASM. This example only declares a tab-scoped counter.

The iOS module hosts a native `DivView` and reports the missing engine through
`onEvent`. It cannot run a program yet. Neither platform configures push or OTA.
