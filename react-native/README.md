# React Native terminal experiment

This is an ARM64 Android debug host for a generated Mecha web app. The app supplies no React components, Kotlin or replacement screens. It follows the [shared Android portability contract](../android/README.md#zero-code-android-portability-contract) for the subset below. It does not change `build@android`.

QuickJS runs the app's pinned Omnishell, DOM and handlers. The Android compiler turns that DOM and CSS into the same card JSON as the default host. Hermes runs React, which turns the card into Fabric views instead of mounting DivKit or a WebView. Taps return to QuickJS by element ID. Storage, bundled fonts and audio use the Android terminal's bridges.

## Build in a fresh directory

Use the [Android prerequisites](../android/README.md#use), Node 22.11 or newer, Android NDK 27.1.12297006 and CMake 3.22.1. Set `APP` to the absolute path of the generated web app and `OMNISHELL` to its installed Omnishell directory. From `react-native/`:

```sh
npm ci
npm run bundle
out=$(mktemp -d)/app
node prepare.cjs "$APP" "$out" aprende Aprende
cd "$out"
deno run -A --no-lock android/terminal/bundle.ts "$OMNISHELL"
gradle -p android :app:assembleDebug
```

Replace the last two arguments with the app name and label. The generator copies web assets into a new directory and refuses an existing output directory or custom Android configuration. Use a fresh emulator: the package ID is the same as the default Android build.

## Check a second app

Repeat the build with `APP` pointing at `examples/hello-android`, its own Omnishell pin and `hello-android Counter` as the last two arguments. From the generated directory, with `REPO` set to the plugin checkout, run:

```sh
bash "$REPO/android/test/portability.sh"
deno run -A --no-lock android/terminal/emulator.ts 'system-images;android-36;google_apis;arm64-v8a' -- python3 "$REPO/react-native/counter_test.py"
```

The first check compares the APK to the web fixture. The second checks the native view hierarchy and taps the web counter through 0 → 1 → 2 → 1.

## Scope

The renderer handles text, solid backgrounds, borders, rows, columns, grids, vertical scrolling and taps. It sends whole frames across the bridge. It does not implement editable controls, images, inline range actions, gradients, overlays, custom scenes, external links or the Android scenario driver. Do not assume visual parity or general app compatibility. There is no iOS host here.
