const { withProjectBuildGradle } = require('expo/config-plugins');

// SDK 54 sets kotlinVersion for modules but RN supplies the buildscript compiler.
// It too must understand quickjs-kt's Kotlin 2.4 metadata.
module.exports = config => withProjectBuildGradle(config, project => {
  project.modResults.contents = project.modResults.contents.replace(
    "classpath('org.jetbrains.kotlin:kotlin-gradle-plugin')",
    'classpath("org.jetbrains.kotlin:kotlin-gradle-plugin:${project.property(\'android.kotlinVersion\')}")'
  ).replace('apply plugin: "expo-root-project"', match =>
    project.modResults.contents.includes('ext.kspVersion') ? match : `ext.kspVersion = '2.3.6'\n${match}`
  );
  return project;
});
