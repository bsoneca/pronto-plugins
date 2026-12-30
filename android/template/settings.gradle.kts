rootProject.name = "__APP__"

pluginManagement {
    repositories {
        google()
        mavenCentral()
        // Google's mirror of Maven Central: on some CI machines Central answered 404 for artifacts it holds
        // (org.jetbrains:annotations:13.0, kotlin-stdlib), failing android-terminal; Gradle asks the next
        // repository on a miss, so this one answers then.
        maven("https://maven-central.storage-download.googleapis.com/maven2/")
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositories {
        google()
        mavenCentral()
        // Google's mirror of Maven Central: on some CI machines Central answered 404 for artifacts it holds
        // (org.jetbrains:annotations:13.0, kotlin-stdlib), failing android-terminal; Gradle asks the next
        // repository on a miss, so this one answers then.
        maven("https://maven-central.storage-download.googleapis.com/maven2/")
//__BRIDGE_REPOSITORIES__
    }
}

include(":app")
