// Inserts made-up health records, through the platform's own Health Connect (Android 14 and later). Two
// packages: the one the scenario reads, and one whose records it must not be given.
plugins {
    id("com.android.application")
}

android {
    namespace = "dev.pronto.health.writer"
    compileSdk = 36

    defaultConfig {
        applicationId = "dev.pronto.health.writer"
        minSdk = 34
        targetSdk = 36
        versionCode = 1
        versionName = "0.1.0"
        buildConfigField("long", "RESTING_BPM", "52L")
    }

    buildFeatures { buildConfig = true }

    flavorDimensions += "who"
    productFlavors {
        create("read") { dimension = "who" }
        create("other") {
            dimension = "who"
            applicationIdSuffix = ".other"
            buildConfigField("long", "RESTING_BPM", "99L")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}
