# React Native terminal experiment

This is an ARM64 Android host for a generated Mecha web app, drawn by React Native. The app supplies no React components, Kotlin or replacement screens. It follows the [shared Android portability contract](../android/README.md#zero-code-android-portability-contract). An app asks for it with `"renderer": "react-native"` in `android/android.json`; the default stays DivKit.

QuickJS runs the app's pinned Omnishell, DOM and handlers. The Android compiler turns that DOM and CSS into the same card JSON as the default host. Hermes runs React, which turns the card into Fabric views instead of mounting DivKit or a WebView. Gestures and typing return to QuickJS by element ID.

The two hosts differ in one Kotlin file. `bin/pronto-android` writes the default Android project, then [`apply.cjs`](apply.cjs) puts [`Screen.kt`](Screen.kt) in place of the template's DivKit one. The activity, links, full screen, unlock, storage, audio, passkeys, autofill, Health Connect, the bridges to an app's own native code and the scenario driver are the template's own.

## Build in an app

Add the setting to `android/android.json`, then from the app's root:

```sh
<this repo>/bin/pronto-android . [name] [label]
./saytw setup@android
./saytw launch@android
```

`setup@android` installs the NDK and CMake too. The first run of `pronto-android` installs React Native's packages here with `npm ci`.

## Build in a fresh directory

[`prepare.cjs`](prepare.cjs) does the same in a copy, for an app that keeps the default renderer. Use the [Android prerequisites](../android/README.md#use), Node 22.11 or newer, Android NDK 27.1.12297006 and CMake 3.22.1. Set `APP` to the absolute path of the generated web app and `OMNISHELL` to its installed Omnishell directory. From `react-native/`:

```sh
out=$(mktemp -d)/app
node prepare.cjs "$APP" "$out" aprende Aprende
cd "$out"
deno run -A --no-lock android/terminal/bundle.ts "$OMNISHELL"
gradle -p android :app:assembleDebug
```

Replace the last two arguments with the app name and label. The generator copies the web assets and `android/android.json` into a new directory and refuses an existing one. Use a fresh emulator: the package ID is the same as the default Android build.

## Check a second app

Repeat the build with `APP` pointing at `examples/hello-android`, its own Omnishell pin and `hello-android Counter` as the last two arguments. From the generated directory, with `REPO` set to the plugin checkout, run:

```sh
bash "$REPO/android/test/portability.sh"
deno run -A --no-lock android/terminal/emulator.ts 'system-images;android-36;google_apis;arm64-v8a' -- python3 "$REPO/react-native/counter_test.py"
```

The first check compares the APK to the web fixture. The second checks the native view hierarchy and taps the web counter through 0 → 1 → 2 → 1.

## Check everything the renderer draws

[`test/gallery.sh`](test/gallery.sh) builds a plain web page with one element per thing a card can hold, runs two scenarios over it with the Android runner, then touches it and reads its pixels. With the app toolchain on `PATH` and one emulator in `ANDROID_SERIAL`:

```sh
sh "$REPO/react-native/test/gallery.sh" "$(mktemp -d)/gallery" "$OMNISHELL"
```

A last argument `divkit` builds the same page on the default host, without the React bundle, and checks its layout and that its packaged pictures are drawn.

## Scope

- [`index.js`](index.js) draws every kind of card `compile.js` makes: text with styled and tappable ranges, images, fields, selects, checkboxes and radios, separators, rows, columns, wrapping rows, grids, layers and 3D scenes, with their gradients, image backgrounds, borders, corners, shadows and opacity. [`card.js`](card.js) turns the card's fields into React Native styles.
- What `compile.js` reports as unsupported (`position: sticky`, `transform`, inner scrolling and the rest) is missing here as it is in the default host. Fix it there, for both.
- An image under `/shell/` is read from the APK, any other from its address. SVG images are not drawn.
- Shadows need Android 9.
- Each change sends the whole card across the bridge.
- There is no iOS host here, and CI does not build this one.
