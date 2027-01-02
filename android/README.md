# android

A native Android host for a pronto app. The host contains no WebView; a [bridge](#bridges-to-the-apps-own-native-code) an app declares may bring a library with its own. The program's own handlers run under SES in QuickJS, screens are drawn by DivKit, and the toolchain is pinned through mise.

## Zero-code Android portability contract

**An app using supported Mecha views ships one implementation.** Start with the working web app and run [the generator and build](#use). The app supplies no Kotlin (except in a declared [bridge](#bridges-to-the-apps-own-native-code)), Android layouts, DivKit cards, alternate HTML, or phone-only handlers. The plugin owns the entire native renderer and runtime. App identity, service URL, signing, optional capabilities and test scenarios are configuration.

- Generate and refresh must leave the web program, screens, styles, messages and handlers untouched. A change to a shared view reaches the next Android build without a second edit. The build may inline CSS imports, convert fonts and assemble the split shell in its output directory.
- The same user actions must reach the same handlers and produce the same navigation, validation and state changes. Verify a representative web journey on Android, including a state change and its visible result. Native typography and controls may differ; clipped content or an unreachable action is a failure.
- Treat missing CSS, DOM or device behavior as a shared host gap. Reproduce it in a framework test and fix it here, without branching on an app or screen name. Report unsupported behavior until it works. A successful APK build alone does not establish parity.

This contract covers the default terminal, not arbitrary browser APIs or a standalone HTML file. A [hatch](#hatches) requiring a separate renderer (for example WebGL) must be identified as an exception. Keep existing vault screens on refresh; never create one to bypass a terminal gap.

## What it adds

- `android/`: a Gradle project from [`template/`](template), its package `dev.pronto.<name>`.
- `.say.yml` rules `setup`, `build`, `test` and `launch`, each answering `@android`. Pronto's `generate` rewrites `.say.json` and leaves this file alone. An app that kept a copy of these rules in its own `.say.yaml` deletes them there: `pronto-android` names each one and writes nothing until then.
- `.config/mise/conf.d/android.toml`: Temurin JDK, the SDK's cmdline-tools, Gradle.
- The bridges [a native terminal](../docs/native-terminal.md) names: sealed **storage** for `device` tables (built: SQLite, every value AES-256/GCM under an AndroidKeyStore key, see below), a **Keystore** key behind one biometric prompt (built for the terminal mode, opt-in: see Biometric unlock below), and an **autofill** service that runs the app's handler over its logins (built for both modes; opt-in in the terminal: see Autofill below).
- `android/android.json` in terminal mode, seeded with an empty scenario list. The legacy vault mode keeps its own `screen.js` and `autofill.json`.

## Two modes

- **Terminal** (the default): the app's own omnishell, at its pinned version (0.28.0 or later, which keeps the session in `localStorage`) and unchanged, runs in QuickJS under SES over a headless DOM (linkedom). Its screens, CSS, forms, sync and guest sign-in are the web's. [`template/terminal/`](template/terminal) compiles that DOM and its CSS to a DivKit card (`compile.js`, `css.js`) and sends taps and typing back as DOM events (`display.js`); Kotlin supplies fetch, storage, timers and the clock (`browser.js`, `TerminalEngine.kt`). The app writes no Android code. CSS that Android cannot draw is listed in the log as unsupported, not silently dropped. Hatches: see below. Passkeys are offered in debug builds only (below).
- **Vault**: an app that already has `android/app/src/main/assets/screen.js` keeps its hand-drawn phone screens.

In terminal mode, `build@android` bundles the interpreter (`android/terminal/bundle.ts`), and `integrate@android` runs the app's CUE scenarios (named in `android/android.json`) on an emulator through real taps and typing (`android/terminal/scenarios.ts`). It uses `PRONTO_BASE` when that is set, and otherwise brings up a stack on a slot. A debug build trusts the machine's local stack: Caddy's local root, and mkcert's when present. With `PRONTO_ANDROID_EMULATOR=1` it first boots a headless emulator of its own (`android/terminal/emulator.ts <system-image> -- <command>`: the first free even console port from 5554, an AVD `pronto-<port>` under `~/.cache/pronto/android/avd`, `ANDROID_SERIAL` set for the command, up to 10 minutes to boot) and ends only that emulator after, whatever the scenarios said; `setup@android` installs the emulator and its system image on macOS only.

### CSS the terminal draws

Beyond the basics, four things the app's stylesheets use are drawn, and the rest of each stays in the unsupported log.

- `@import "x.css";` (or `url(x.css)`) in a sheet's leading run (after comments, `@charset`, `@layer` statements and other imports, as CSS allows) is inlined where it stands by `bundle.ts`, from the file beside the importing sheet or else under `shell/` (omnishell injects a screen's sheet as a style, so on the web its imports are the page's). The rewritten sheet is an asset of the debug, release and rehearsal source sets (`build/generated/terminal-css`), which outrank `main`, whose `../../shell` holds the original. An import of another origin, outside `shell/`, with a media, layer or supports condition, after another rule, repeating a sheet in progress or naming a missing file is still reported.
- `grid-template-columns` of unequal tracks (`1fr 2fr`, `120px 1fr`, `repeat(2, 1fr) 80px`, `minmax(x, 1fr)`) draws each grid row as a horizontal container of weighted and fixed-width cells (a weight is the cell's width in dp, gaps included). `auto`, `min-content`, `auto-fit` of unequal tracks, a cell spanning fixed and flexible tracks and `display: contents` children are reported.
- `flex-wrap: wrap`: a child that grows takes a whole line when its `flex-basis` is `100%`, and otherwise its content's width. It does not then grow to fill its line, as it would in a browser.
- An SVG as a `background-image`, and a `mask` over a `background-color`, are drawn by the host for the box they are in (`Drawn.kt`), with their size and position, so the box needs a width and a height the stylesheet gives or its parent fills. A mask that is a gradient is reported, and so is an SVG on a box as high as its content.
- An empty `::before` or `::after` (`content: ""`) with a size is a box beside the children: in a flex or grid container, or with `display: block`. One out of the flow is reported.
- `position: fixed` with an inset on each axis is a layer over the page, by `z-index`: `inset: 0` stretches to the whole screen, and an edge pinned (`left: 0; right: 0; bottom: 0`, or `top: 8px; right: 12px`) is aligned there with its insets as margins. On a page that scrolls, the layers are a card of their own that the host draws over it, so they stay in place. A layer takes the touches on it unless it has `pointer-events: none`, and one with `overflow-y: auto` and a `max-height` scrolls what is higher than it. One put away, with `opacity: 0` and `pointer-events: none` or moved off by its whole size (`translateY(100%)`), is not drawn. One with no inset on an axis is reported, and so is `absolute`.
- `position: sticky` with a `top` or a `bottom` keeps its distance from that edge of the window as the page scrolls, inside its parent, over what comes after it.

### Pictures

An `<img>` or a CSS `background-image` under `/shell/` is read from the APK, so it needs no network. One the APK lacks, and any other, is fetched from its address.

A `fetch` answers with its bytes too (`arrayBuffer`, `blob`). A link or `window.open` to a `Blob` of type `application/pdf` opens in the phone's PDF viewer, which may read that one file and no other; a blob of another type opens nothing and is logged. A script's own `click()` on such a link opens nothing: the person taps it, or the script calls `window.open`. One with a `download` attribute opens nothing when tapped either, and nothing is logged. The file stays in the app's private cache until the next PDF is opened or the app next starts, so also after the person signs out.

### The whole screen

A page requests edge-to-edge display with `<html data-display="fullscreen">`. `MainActivity` hides the system bars and keeps the cutout and keyboard clear. Other pages scroll inside the bars, which take the page's background colour, with dark icons over a light one. Both modes resolve viewport units and height media queries against the available space and update on resize. A fullscreen scenario can assert `{fills: {of: selector, within?: 0.1}}` to check that the element spans at least 90% of one screen axis.

### The rehearsal build, versions and production (PRONTO-488)

The launcher ignores scenario extras in every build. In debug and rehearsal only, `launch@android` and `integrate@android` use a separate `ScenarioActivity` protected by Android's `DUMP` permission. Use an isolated test emulator. The base must match the packaged address or use HTTPS with an explicit port on `localhost`, `127.0.0.1` or `10.0.2.2`. Set `-PprontoBase` at build time for a deployed address. Refresh the app's launch rule as well as its sources.

Only the scenario runner supplies a per-run verifier. Without it no driver starts. The driver uses an abstract local socket forwarded by adb, checks the peer UID and requires the matching secret on every request. The runner removes the forward and stops the app at the end. Storage and software passkeys are scoped to the actor and canonical origin. Debug and rehearsal start fresh on upgrade because older test records lack an origin. Release builds pin their existing device tables to the first packaged origin on upgrade.

- **`rehearsal`** (a build type beside debug and release): the release build's code and settings, signed with the debug key, with the scenario driver and the `base`, `actor` and `path` extras on (`pronto_driver` is `on` in it, `off` in a release, and a debug build is debuggable). Scenarios run on it, so what they check is the release's code; the build signed with the release key never answers a driver (the driver's session answer carries the session token). It runs the debug build's driver and passkey stand-ins (`src/debug`'s files are added to its sources) and trusts the machine's local roots as the debug build does, since it could not reach the local stack otherwise. `integrate@android` takes the build type from `PRONTO_ANDROID_BUILD` (`debug` by default, `rehearsal` on request) and runs the scenarios on `app-<type>.apk`.
- **Versions** are Gradle properties, in both modes: `-PprontoVersionCode=<n>` and `-PprontoVersionName=<x.y.z>` (defaults 1 and 0.1.0), so a refresh of the host never reverts them.
- **The device log** (tag `pronto`): a debug or rehearsal build's has the page's console and each exception whole. A release's has neither's text, and none of the page's names or addresses: only that the page logged an error, and an exception's class and place. `DeviceLog.kt` is the one file that writes to it, and a unit case refuses any other. Two things are outside the rule: the trace Android itself logs when an app crashes, and what the SVG library says of a malformed picture, which may quote that picture.
- **Production** (`android/template/terminal/scenarios.ts`): where the base is an app's released address (a dotted host that is not this machine's), only scenarios marked `production: true` run, as the web runner's (`tests/scenarios.ts`). A production scenario holds one actor at most and read-only steps (`open`, `see`, `hidden`, `attached`, `count`, `text`, `value`, `attr`, `fills`, `pause`, `shot`, `keep`, `closeDialogs`): a `signUp`, `signIn`, `pay`, tap or typed step is refused when the scenarios load, at any base. A production run also fails if the app made any request that is not a GET (the driver's request log).

### Sealed storage

In terminal mode the `__native_kv_*` bridges (`localStorage`, where omnishell keeps the `device` tables) write to SQLite (`terminal-sealed.db`, table `kv(ns, actor, k, v)`), never to plain text. Each value is sealed with AES/GCM/NoPadding under an AndroidKeyStore AES-256 key (`pronto-terminal-store`, no user authentication): a fresh 12-byte nonce, a 128-bit tag, and the address `actor NUL ns NUL k` as associated data, stored as nonce followed by ciphertext. A value that does not open (tampered, or moved to another address) is an error: it logs `PRONTO STORE refused <ns>/<k>` (a release: `<ns>` alone) and throws to the page, never reading as absent; a write that does not land throws too. Values an earlier build left in SharedPreferences move in on first use and the preferences are cleared. The seal (`Seal` in `SealedStore.kt`) is pure over a `SecretKey`, so a JVM test (`SealTest.kt`) runs it on a software key. Scenarios can assert `{undisclosed: "text"}`: no file in the app's private directory (read with `run-as`) holds the text.

### Biometric unlock

An app asks for it with `"unlock": "biometric"` in `android/android.json` (held to `#Host`'s `unlock`, default `none`, which prompts nobody). With it the terminal starts only after one strong-biometric prompt per process (`Unlock.kt`):

- The prompt opens a random AES-256 data key. It is wrapped by an AndroidKeyStore key (`pronto-terminal-unlock`) that requires a strong biometric for every use and is destroyed when a new fingerprint or face is enrolled.
- The sealed storage above then seals under that data key, in a file of its own (`terminal-unlocked.db`), and the data key lives only in the process's memory.
- The wrapped key is written before any row is.
- The prompt has three outcomes, each logged as `PRONTO UNLOCK <outcome>`:
  - `opened`: the terminal starts.
  - `canceled` or `refused`: the reason is shown on the screen and the terminal stays shut.
  - `lost` (rows with no wrapped key, or a key the Keystore invalidated): the reason is shown and nothing is silently recreated.
- The wrap is pure over an initialised cipher, so a JVM test (`UnlockTest.kt`) runs it on a software key. Only the prompt needs a phone, where an emulator's fingerprint answers it (`adb emu finger touch 1`).

### Autofill

The vault mode always fills. A terminal app asks for it with `"autofill": true` in `android/android.json`, which needs `"unlock": "biometric"` (`#Host` sets it, and refuses `"none"` beside it): a fill hands out secrets, so it opens only behind a prompt. With it the build declares `FillService` and `FillActivity` and seeds `autofill.json`, the app's to point at its own handler and columns:

- The service answers a login form in another app or site with one locked entry, "Unlock <label>".
- Choosing it opens `FillActivity`, which runs the biometric prompt above and boots the terminal headless over the opened key.
- It states the probe (the asking app's package and its signing certificates, or the site's domain) to the app's handler, compiled as a screen compiles it (`main.js` `__ask`, omnishell's `evaluateRole`). It never runs a second implementation.
- One dataset is offered per login the handler picks. The secret is read by id from the store's rows and goes only into the dataset.
- An app login with no signer yet is pinned to the asking app's certificate on first fill.

The ask's pure half (`Fill.kt`: reading the form, the probe, and the picks and pins from the handler's reply) is the same file in both modes, tested on the JVM (`FillTest.kt`, `AskTest.kt`). The fill itself is covered on an emulator by [`test/autofill`](test/autofill): a terminal vault ([`vault`](test/autofill/vault), prontokeep's `Login` entity and `match` handler, copied) and a native app with a username and a password field ([`asker`](test/autofill/asker)). Its scenario signs in behind the fingerprint, stores a login for the asker's package, turns the service on, launches the asker, taps its username field, chooses "Unlock <label>", touches the sensor, picks the login, asserts that both native fields hold the stored values, and reads the asker's signing-certificate pin back in the vault. `emulator.sh` gives an emulator a screen lock and an enrolled fingerprint once; `run.sh <scratch-dir> <omnishell-dir>` writes the vault into a scratch app as `bin/pronto-android` does, builds both apps and runs the scenario (`ANDROID_SERIAL` names the emulator).

### Health Connect

A terminal app reads the phone's Health Connect by naming what it reads in `android/android.json`:

```json
{"health": {"read": ["SleepSession", "HeartRate"], "origins": ["com.example.watch"]}}
```

- `read`: the record types, of `SleepSession`, `RestingHeartRate`, `HeartRateVariabilityRmssd`, `ExerciseSession`, `HeartRate` and `Distance`.
- `origins`: the packages whose records are given. At least one: there is no "every app".
- Without `health` (the default) the app gets no bridge, permission or library.

With it the manifest gets each type's read permission, `READ_HEALTH_DATA_HISTORY`, the `<queries>` entry for Health Connect and the screen that says why the data is read (`HealthRationaleActivity`, which Android needs before it asks). The page, a host-DOM hatch for instance, asks through `navigator.health` (`browser.js` over `__native_health`, answered by `Health.kt`); it is absent on any other host.

| Call | Answers |
| --- | --- |
| `status()` | `{status: "available" \| "update_required" \| "unavailable", granted: [types], history}` |
| `request(types)` | the system's dialog, then `{granted, history}` |
| `read(type, start, end, pageToken)` | `{records, pageToken}`; follow `pageToken` until it is null, even past an empty page |
| `changesToken(types)` | `{token}` |
| `changes(token)` | `{changes: [{upsert: record} or {deleted: id}], token, more}` |

A record is plain JSON in Health Connect's own field names, nothing mapped: `recordType` (the class name, as `SleepSessionRecord`), `metadata: {id, lastModifiedTime, dataOrigin}`, ISO 8601 instants, zone offsets (`"Z"`, `"+HH:MM"` or null), enums as Health Connect's integers and a length as `{inMeters}`.

A refusal rejects, and is never an empty answer. The error's `name` is `HealthDenied`, `HealthUnavailable`, `HealthUpdateRequired`, `HealthUndeclared` (a type not in `read`), `HealthTokenExpired` (read again and take a new token) or `HealthError`. Without the history permission Health Connect itself gives only the 30 days before the first grant: `history` says which. The log holds types and counts, never a value.

A debug or rehearsal build takes other origins from the start extra `health_origins` (comma-separated; the scenario runner passes `PRONTO_ANDROID_HEALTH_ORIGINS`). A release ignores it.

[`test/health`](test/health) runs it on an Android 14 or later emulator: `run.sh <scratch-dir> <omnishell-dir>` (`ANDROID_SERIAL` names the emulator) has two writer packages insert made-up records, then grants through the system's dialog, reads, checks that the other package's records are not given, and checks both refusals.

### Bridges to the app's own native code

A step that only a native library can do, such as a vendor's camera or identity SDK, is a bridge the app declares by name in `android/android.json`:

```json
{"bridges": {"identity": {
  "class": "IdentityBridge",
  "permissions": ["android.permission.CAMERA"],
  "dependencies": ["com.example.sdk:capture:1.2.3"],
  "repositories": [{"url": "https://maven.example.com/releases", "groups": ["com.example.sdk"]}]
}}}
```

- `class`: a Kotlin class in `android/bridges/`, in the application id's package. The folder is the app's: a refresh never writes it.
- `permissions`: added to the manifest, and asked for when the bridge opens.
- `dependencies`: Maven coordinates, each at one version. A library's own manifest is merged into the app's, so it may add permissions this list does not name: `aapt2 dump permissions <apk>` shows them all.
- `repositories`: where a library that is not on Google's repository or Maven Central comes from. A repository gives only its `groups` (and their subgroups), and those come from nowhere else.
- Without `bridges` (the default) the app gets no bridge, permission or library.

The class implements one function of `Bridges.kt`. It runs on the main thread, on a new object for each opening:

```kotlin
class IdentityBridge : Bridge {
    override suspend fun open(activity: ComponentActivity, message: JSONObject, say: (JSONObject) -> Unit): JSONObject =
        suspendCancellableCoroutine { waiting ->
            val capture = Capture(activity, message.getString("token"))
            waiting.invokeOnCancellation { capture.close() }
            capture.start(
                onShown = { say(JSONObject().put("kind", "shown")) },
                onEnd = { waiting.resume(JSONObject().put("outcome", "finished")) },
                onClosed = { waiting.resume(JSONObject().put("outcome", "abandoned")) },
            )
        }
}
```

A host-DOM hatch opens it through `navigator.bridges`, which is absent on any other host, so the same hatch keeps its web path:

```js
const { outcome } = await navigator.bridges.open("identity", { token }, { onMessage, signal });
```

- **The answer** is what `open` returns, as JSON. The bridge itself says that the person closed its screen, and sets its own time limit (`withTimeout`).
- **`onMessage`** hears what the bridge `say`s on the way.
- **`signal`** closes the bridge: the coroutine is cancelled and the promise rejects with the signal's reason. Pass the hatch's own, so leaving the screen takes the camera down. The host cancels it too when the activity goes.
- **A refusal rejects.** The error's `name` is `BridgeDenied` (a permission refused; `permanent` is true when Android will not ask again, and `navigator.bridges.settings()` opens the app's page in the system's settings), `BridgeUndeclared`, or `BridgeError` (the class threw, or its time passed).
- **Who can open one:** only the app's own code, by a declared name. The bridge loads no page and has no origin.
- **The log** holds names, never a message, which may carry a session's token. An exception's own message is not logged or passed on either.
- **If Android ends the app or recreates its activity** while the bridge is open, as a rotation does, the page starts again and hears no answer, so it asks the backend how the attempt ended.

[`test/bridge`](test/bridge) runs it on an emulator with a stand-in that takes a picture with the emulated camera: `run.sh <new-scratch-dir> <omnishell-dir>` (`ANDROID_SERIAL` names the emulator) allows and refuses the camera through the system's dialog, reads the answer, and checks that a bridge past its time or left by the page is taken down.

### Hatches

A host-DOM module that uses supported APIs runs unchanged, including playback of packaged MP3s. A hatch that needs an unsupported renderer can use the Unity host's binding contract (pronto-csharp `docs/pronto-unity-hatch-contract.md`, v2). That binding is the app's `binding.json` and its pure module (`init`, `view`, `gesture`, `tick`, `ad`), and Unity runs the same files.

- **Declaring one:** `android/android.json` names the bindings, for example `"hatches": {"battle": {"binding": "unity/hatches/battle/binding.json"}}`.
- **Building:** `build@android` turns every host-DOM hatch the shell declares into one module of its own, with the hatch's imports inlined, because QuickJS resolves no relative import between the app's files. `TerminalEngine` registers each module at the hatch's web address, so omnishell mounts, pauses and stops it unchanged. A bound hatch's module is [`bound.js`](template/terminal/bound.js) over the app's pure module, and the web's module is never loaded.
- **Running:**
  - The driver reads the screen through the binding's selectors.
  - It draws the view's nodes under `div#hatch-<name>`, like any element.
  - A tap on one of them becomes `gesture()`.
  - It carries out an outcome only within the binding: one form of `submits`, one element of `clicks`.
  - Anything else is `PRONTO FAULT hatch <name>: ...`, and the state is kept.
- **A v3 scene** (3D: `scene`, `model`, `anim`, `camera`, `audio`, the contract's "Contract v3") is drawn natively:
  - `bound.js` checks it as the Unity host does (an unknown attribute, a non-number, a model with neither or both of `shape` and `prefab`, an unknown shape, a colour that is not `#rrggbb`, a child under a 3D kind is a `PRONTO FAULT`) and keeps it in the DOM with its attributes and classes, so a scenario counts `#scene .model` and reads `#scene[data-fight]`.
  - `compile.js` compiles the scene element, children included, to one DivKit `custom` div, `custom_type: "pronto-scene"`, sized by the element's CSS (else the page's width and a square). Its `custom_props` is `{background, camera: {x, y, z, lookX, lookY, lookZ, fov}, models: [{key, shape, prefab, color, x, y, z, rx, ry, rz, sx, sy, sz}], anims: [{key, target, clip, duration, dx, dy, dz, spin, loop}], audios: [{key, clip, volume, loop}]}`, numbers as numbers and the contract's defaults applied.
  - `SceneView.kt` (made by `Screen.kt`'s `SceneAdapter`) draws it with OpenGL ES 2.0: the six primitives at Unity's sizes, one directional light, Unity's left-handed transforms, the camera, and the background as the clear colour. An anim whose key appeared runs its tween out and back, turning `spin`. An audio whose key appeared plays the APK asset `unity/audio/<clip>.wav` or `.ogg`. A `prefab` draws as a cube. Each bind logs `PRONTO SCENE drew <n> models` (tag `pronto`); a clip the app does not ship is `PRONTO SCENE audio <clip> not shipped`, a prefab `PRONTO SCENE prefab <name> not on Android`, once each (a release leaves the name out).
- **Flags** (`ctx.flags`, `{key: boolean}`): a module that lists flags in its own `export const flags = ["key", ...]` is given those of the door's, asked with `POST /ofrep/v1/evaluate/flags` on the app's own origin (the account's token when the page holds one; a guest asks without). Every hatch shares one answer until the person changes, and a hatch mounted after that is given the new person's. The first frame is drawn with `{}`, and the view is drawn again when the door answers, so a module decides what a flag changes in `view`, not in `init`. A module that lists none sees `{}` as before and the door is not asked. A door that does not answer is `PRONTO FAULT hatch <name>: flags could not be read: ...`, never every flag off silently. `globalThis.__hatchFlags`, when set, replaces the door's answer (a test's or a scenario's). The binding names no flag. `ctx.host` is `"android"` here and absent on the Unity host, which hands a module the door's flags whole and reads no `flags` export: a module that must change only the phone's drawing asks for `ctx.host === "android"` as well as its flag.
- **Held input** (a ticked hatch whose binding lists `input`): `bound.js` mounts a touch layout beside the hatch, `div#hatch-<name>-pad` holding one `button[data-hatch-hold=<control>]` per control in the binding's order. `compile.js` gives each one DivKit's `press_start_actions` and `press_end_actions` (`pronto://press/<id>`, `pronto://release/<id>`) and no tap. `MainActivity` hands them to `display.js` as `pointerdown` and `pointerup`. Each tick gets the controls held then, in the binding's order, as Unity's keyboard gives them. A press let go before the tick still counts for that one tick.
- **Not yet:** there is no ad network, so an ad ends `none`.

### Passkeys

`navigator.credentials` is the host's (`browser.js` over `__native_passkey`, answered by Kotlin's `Passkeys`), so omnishell's own register and sign-in ceremonies run unchanged. There are two source sets, like `Driver.kt`:

- **debug**: a software authenticator (EC P-256, ES256, "none" attestation, user always verified), its credentials kept per actor in SharedPreferences. Its clientDataJSON `origin` is the app's base origin, as a browser at that door would send, so the door's pinned origin accepts it. This is what lets `integrate@android` run a scenario that signs up with a passkey (`signUp`), unchanged from the web.
- **release**: the device's passkeys, through Credential Manager (androidx.credentials; Play services before Android 14). The page's options go to it as WebAuthn's JSON and its answer comes back the same way. Its clientData origin is the app's signing certificate (`android:apk-key-hash:...`), not a page. `android/android.json`'s `signing` lists the SHA-256 fingerprints of the certificates that sign the release (`AB:CD:...`, as keytool prints them), and `pronto-android` writes them into `android_surface.cue`:
  - `code: capabilities: auth: android`: the door's auth admits those origins (mecha's `WEBAUTHN_ANDROID_ORIGINS`, passed by release@gcp and release@k8s; pronto 0.24.1-gcp.129, mecha 0.18.1-host.12);
  - the app's statement in the door's `/.well-known/assetlinks.json` (`get_login_creds` and `handle_all_urls`), so Android lets the app use the door's relying party. The Unity player's statement joins it in the same file ([assetlinks](../assetlinks/assetlinks.cue)).

  Without `signing`, the door admits no app, and a release's ceremony is refused there as a browser's at a wrong origin would be.

### Signing a release

`:app:assembleRelease` signs the APK only when `PRONTO_ANDROID_KEYSTORE` (a path), `PRONTO_ANDROID_KEYSTORE_PASSWORD` and `PRONTO_ANDROID_KEY_ALIAS` are all set; without them it makes the unsigned APK it always did, so ci and the gates need no secret. The key itself is never a file in a repo: it is one Secret Manager secret, a JSON value `{"keystore": <base64 PKCS12>, "password": ..., "alias": ...}` that the app's owner puts once with their own command.

`android/android.json`'s `release` says where it lives:

```json
{"release": {"project": "my-project", "secret": "android-release-signing"}}
```

`secret` defaults to `android-release-signing`; `project` is the Secret Manager project. With `release`, `pronto-android` writes `android/sign-release.sh` (none without it). Run `sh android/sign-release.sh` signed in to gcloud: it reads the secret's latest version with your own gcloud (`ANDROID_SIGNING_PROJECT` and `ANDROID_SIGNING_SECRET` override the names), writes the keystore to a mode-600 temporary file removed on exit, exports the three variables, runs Gradle as `build@android` does (the app's mise), checks the APK with the SDK's `apksigner verify --print-certs` and prints the signer's SHA-256. That fingerprint is what `signing` lists, so the door admits the release's passkeys. It needs `gcloud` and `jq`.

Or, in the SOPS form an app has used since PRONTO-155, the key is a Secret in a SOPS file (age), by path from `android/`:

```json
{"release": {"file": "secrets.mac.enc.yaml", "secret": "android-release-signing"}}
```

`{file, secret}` and `{project, secret}` are alternatives: naming both is refused. For the SOPS form `sign-release.sh` decrypts with `tools/secrets/get.sh` at the repository's root (found with `git rev-parse --show-toplevel`) instead of gcloud. Either form passes its arguments to Gradle (`sh android/sign-release.sh -PprontoBase=<url> -PprontoVersionCode=<n> -PprontoVersionName=<x.y.z>`), runs Gradle with `--no-daemon` (a daemon would outlive the script and keep the key's password in its environment), removes the keystore on every exit path, and prints the signer's SHA-256 upper-case and colon-separated, the form `signing` and the assetlinks take.

With `release`, `build@android-release` runs it: `PRONTO_ANDROID_RELEASE_BASE` (the app's released address), `PRONTO_ANDROID_VERSION_CODE` and `PRONTO_ANDROID_VERSION_NAME` are required, and the rule fails naming any that is missing. It is heavy: run it under `tests/slot.ts`.

Scenario steps beyond the DOM's: `autofillService` (turns a service on, `<package>/<service>`), `launch` (another app's activity), `native` (a view of any app, found with `uiautomator dump` by `id` or `text`, then tapped with `tap` or held to `is`/`has`) and `finger` (the emulator's sensor, once a biometric prompt is up; an `open` with `unlock: true` meets its app's prompt the same way, `unlock: "touch"` touches the sensor without waiting for the terminal, and `unlock: "cancel"` dismisses the prompt and leaves the terminal shut), `log` (the app's own log lines: a string some line has, or `{absent: ...}`, as `PRONTO UNLOCK opened` and `PRONTO UNLOCK canceled` say the prompt's outcome), `signUp`, `pay` (the stand-in checkout), `address`, `response` (a request the page made and what it answered), and a step's `flag`/`unless`.

## Use

From a bootstrapped pronto app whose four verbs are green:

```sh
<this repo>/bin/pronto-android . [name] [label]
./saytw setup@android
./saytw launch@android
```

`bin/pronto-android` exports [`host.cue`](host.cue)'s files with this repo's pinned CUE and writes them. The mise steps between are in the [root README](../README.md#pronto-android). The [`pronto-android` skill](../skills/pronto-android/SKILL.md) adds or refreshes the host. Use `./saytw build@android` to build without launching.

**An unchanged app builds nothing.** Where the app's CUE module holds bayt, `build@android`, `launch@android` and `test@android` go through two bayt targets in `android/bayt.cue`, `apk` and `unit-test`: Gradle runs only when an input changed, and a deleted APK is restored. A build whose sources change while Gradle runs fails and stores nothing: build again, and that build starts clean. A source edited while Gradle runs outside these targets (`integrate@android`, `build@android-release`, Android Studio) is not covered: a later build can take what Gradle made of it for the older source's. On a new machine the second build runs Gradle once more, because the first one creates the debug key. `android/terminal/inputs.ts` first writes `android/.inputs`, a digest of what the APK takes from outside `android/`: `shell/`, ignored files included, the bundle as just built (so omnishell, bound hatches and the machine's local roots), the tools' versions, the user's Gradle properties and the debug key. The APK holds those roots, so the targets ask bayt for no remote cache; do not set `BAYT_CACHE_REMOTE`, which overrides that. This needs bayt 0.81 or newer; with an older one the rules call Gradle. `integrate@android` and `build@android-release` call Gradle directly.

It is a project of its own on purpose. Added to the app's graph (`build: project: targets`), the same two targets made every export of a large program many times bigger.

**The renderer is a setting.** `"renderer": "react-native"` in `android/android.json` draws the cards with [React Native](../react-native) instead of DivKit, with the same commands. `bin/pronto-android` then needs Node 22.11 or newer to write the bundle into the app; building the app does not. Remove the setting and refresh to go back.

`launch@android` runs on the one device connected. With several it refuses and lists them; name one with `ANDROID_SERIAL=<serial> ./saytw launch@android`.

## Tests

- [`tests.cue`](tests.cue): the host's exported files, checked with `cue vet`.
- The `android-terminal` CI job generates and refreshes a host from only the web counter and toolchain in [`hello-android`](../examples/hello-android). It checks for source changes, builds the APK and runs [`test/portability.sh`](test/portability.sh) against the original fixture. The separate `android-host` job exercises its legacy vault project.
- [`test/host_test.ts`](test/host_test.ts): Deno tests of the template's `host.js`.
- [`test/bound_test.ts`](test/bound_test.ts): Deno tests of the hatch driver `bound.js` over linkedom.
- [`test/autofill`](test/autofill): the terminal autofill scenario on an emulator (see Autofill); the runner's pure parts (`nativeNodes`, `findNative`, `nativeHolds`) are cases in `tests/unit/android_scenarios.cue`.
- [`test/health`](test/health): the Health Connect scenario on an emulator (see Health Connect).
- [`test/bridge`](test/bridge): the scenarios of an app's own native code on an emulator (see Bridges).
- `test@android` in an app runs the template's JVM tests ([`FillTest.kt`](template/app/src/test/kotlin/FillTest.kt)).

```sh
./saytw --script tools.nu cue vet -c ./android
deno test --allow-read --allow-env android/test/host_test.ts android/test/bound_test.ts
```

**JVM unit cases are data.** The cases of the native code's JVM tests (`Signer`, `Fill.probe`/`targets`, `Ask`, `Seal`, `Unlock`, `OpenPolicy`, `RandomPolicy`, `HealthJson`) are in [`cases.cue`](cases.cue), exported to each app as `android/app/src/test/resources/android_cases.json`; `FillTest`, `AskTest`, `SealTest`, `UnlockTest`, `OpenTest` and `HealthTest` (in an app with `health`) are loops over it (`Cases.kt` loads it). Add a case in CUE, never in Kotlin; `test@android` runs them.
