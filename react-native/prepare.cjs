// Generate a disposable debug project. Never refresh a user's Android project in place.
const fs = require('node:fs');
const path = require('node:path');
const {execFileSync} = require('node:child_process');
const [source, output, name = path.basename(source), label = name] = process.argv.slice(2);
if (!/^[a-z][a-z0-9_-]*$/.test(name)) throw Error('Invalid app name');
fs.mkdirSync(output);
for (const file of ['program.cue', 'shell', 'messages', '.pronto/manifest.json', '.pronto/shell', 'android/android.json', 'android/bridges']) {
  const from = path.join(source, file);
  if (fs.existsSync(from)) fs.cpSync(from, path.join(output, file), {recursive: true});
}
execFileSync(path.join(__dirname, '../bin/pronto-android'), [output, name, label], {stdio: 'inherit'});
const app = path.resolve(output, 'android/app');
function replace(file, pattern, replacement) {
  const target = path.join(app, file);
  const original = fs.readFileSync(target, 'utf8');
  const updated = original.replace(pattern, replacement);
  if (original === updated) throw Error(`Unexpected Android template: ${file}`);
  fs.writeFileSync(target, updated);
}
const pkg = `dev.pronto.${name.replaceAll('-', '_')}`;
const screen = path.join(app, 'src/main/kotlin', pkg.replaceAll('.', '/'), 'Screen.kt');
if (!fs.existsSync(screen)) throw Error('Only the terminal mode is drawn by React Native');
fs.writeFileSync(screen, fs.readFileSync(path.join(__dirname, 'Screen.kt'), 'utf8').replace('__APPLICATION_ID__', pkg));
replace('src/main/AndroidManifest.xml', '<application', '<application android:name=".TerminalApplication"');
const version = require('./package.json').dependencies['react-native'];
fs.cpSync(path.join(__dirname, 'jni'), path.join(app, 'src/main/jni'), {recursive: true});
replace('build.gradle.kts', 'android {', `android {
    ndkVersion = "27.1.12297006"
    buildFeatures { prefab = true }
    externalNativeBuild { cmake { path = file("src/main/jni/CMakeLists.txt") } }
    defaultConfig {
        ndk { abiFilters += "arm64-v8a" }
        externalNativeBuild { cmake { arguments += "-DANDROID_STL=c++_shared" } }
    }`);
replace('build.gradle.kts', /(?:    implementation\("com\.(?:yandex\.div|github\.bumptech\.glide):.*\n)+/,
  `    implementation("com.facebook.react:react-android:${version}")
    implementation("com.facebook.react:hermes-android:${version}")
`);
fs.mkdirSync(path.join(app, 'src/main/assets'), {recursive: true});
fs.copyFileSync(path.join(__dirname, 'index.android.bundle'), path.join(app, 'src/main/assets/index.android.bundle'));
