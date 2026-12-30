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
// The renderer is the app's setting (android/android.json); pronto-android writes the host it names.
const config = path.join(output, 'android/android.json');
fs.mkdirSync(path.dirname(config), {recursive: true});
fs.writeFileSync(config, JSON.stringify({scenarios: [], ...(fs.existsSync(config) ? JSON.parse(fs.readFileSync(config, 'utf8')) : {}), renderer: 'react-native'}, null, 2) + '\n');
execFileSync(path.join(__dirname, '../bin/pronto-android'), [output, name, label], {stdio: 'inherit'});
