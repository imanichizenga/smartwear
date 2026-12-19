import java.util.Base64

pluginManagement {
    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "9.1.1" apply false
    id("org.jetbrains.kotlin.android") version "2.4.0" apply false
    // Firebase Cloud Messaging (push). Applied by :app only when android/app/google-services.json is present.
    id("com.google.gms.google-services") version "4.4.3" apply false
}

include(":app")

// The Navigation SDK replaces the Maps SDK and requires its own Google Cloud entitlement.
// Maps-only builds use the ordinary Maps SDK and hand driving directions to the phone.
val mapsOnly = providers.gradleProperty("dart-defines").orNull.orEmpty().split(",").any {
    String(Base64.getDecoder().decode(it)) == "MAPS_ONLY=true"
}
if (mapsOnly) {
    project(":google_navigation_flutter").projectDir = file("external-navigation")
}
gradle.extra["mapsOnly"] = mapsOnly
