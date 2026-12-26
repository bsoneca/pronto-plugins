const Metro = require('metro');
const {getDefaultConfig} = require('@react-native/metro-config');

const config = getDefaultConfig(__dirname);
config.watchFolders = [__dirname];
config.maxWorkers = 2;
Metro.runBuild(config, {
  entry: 'index.js',
  platform: 'android',
  dev: false,
  minify: true,
  bundleOut: 'index.android.bundle',
});
