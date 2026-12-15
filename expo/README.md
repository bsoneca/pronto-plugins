# Expo terminal

`bin/pronto-expo <app-dir> [app-name]` adds or refreshes an Expo development
host in a Pronto app. React Native mounts one Fabric view and handles exit and
error events. Only DivKit draws screens. The `asset://<app-name>/` URI selects
a route inside the packaged program, never a remote script.

## Run on Android

From this repository, try [hello-android](../examples/hello-android/program.cue)
with a connected emulator or phone (API 26+):

```sh
bin/pronto-expo examples/hello-android
cd examples/hello-android
./saytw setup@expo
./saytw build@expo
./saytw test@expo
./saytw launch@expo
```

The [host](host.cue) merges `@expo` into `.say.json` beside `@android`.
Setup locks Node, Java and the Android SDK through mise, installs npm packages
from the lockfile and runs Expo prebuild. Keep `.config/mise/mise.lock` with
the generated host. Rerun setup after refreshing the plugin.

Build, test and launch run the app's Bayt `generate` task first. Sayt resolves
Omnishell through mise. Expo's own Gradle wrapper builds the debug APK under
`expo/android/app/build/outputs/apk/debug/` and runs the terminal's JVM tests.
Launch installs the debug app and starts Metro. Expo Go lacks this module.

Tap + twice, then −. The counter should go from 0 to 2 to 1. Backgrounding
and resuming keeps 1. Force-stopping and relaunching starts a new tab at 0,
as the program declares. Android Back exits at the root.

## What the native view shares

[Gradle](template/modules/terminal/android/build.gradle) packages the example's emitted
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
