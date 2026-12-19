import java.io.ByteArrayOutputStream
import java.util.Base64
import java.util.Properties
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Push needs the Rider app's own Firebase config: same Firebase project, a second Android app with package
// tz.co.roomofjeans.rider → google-services.json saved as apps/rider/android/app/google-services.json (committed, like
// the customer app's — it holds no secrets). Without it the app builds and runs with push switched off.
if (file("google-services.json").exists()) {
    apply(plugin = "com.google.gms.google-services")
}

/**
 * The display-only Google Maps key, from (first match): --dart-define=MAPS_API_KEY=…,
 * the MAPS_API_KEY environment variable (EAS/CI secrets), or MAPS_API_KEY in android/local.properties.
 * Places/Geocoding/Routes never use it — those go through the API with the DB-stored server key.
 */
fun mapsApiKey(): String {
    val defines = (project.findProperty("dart-defines") as String?)
        ?.split(",")
        ?.mapNotNull { runCatching { String(Base64.getDecoder().decode(it)) }.getOrNull() }
        ?.associate { it.substringBefore("=") to it.substringAfter("=", "") }
        .orEmpty()
    defines["MAPS_API_KEY"]?.takeIf { it.isNotBlank() }?.let { return it }
    System.getenv("MAPS_API_KEY")?.takeIf { it.isNotBlank() }?.let { return it }
    val local = rootProject.file("local.properties")
    if (local.exists()) {
        val p = Properties().apply { local.inputStream().use { load(it) } }
        p.getProperty("MAPS_API_KEY")?.takeIf { it.isNotBlank() }?.let { return it }
    }
    return ""
}

/**
 * Release signing (the Play upload key). Read from android/key.properties (git-ignored, for a local machine) or the
 * environment (CI secrets — see docs/CONFIGURATION.md):
 *   storeFile     | ANDROID_KEYSTORE_PATH      (path to the .jks; CI decodes it from a base64 secret)
 *   storePassword | ANDROID_KEYSTORE_PASSWORD
 *   keyAlias      | ANDROID_KEY_ALIAS
 *   keyPassword   | ANDROID_KEY_PASSWORD
 * Debug builds keep the debug key. A release build without all four stops with a clear error, unless
 * ALLOW_DEBUG_SIGNED_RELEASE=true is set (local QA APKs only — such a build can never be uploaded to Play).
 * Keys are never committed.
 */
val releaseSigning: Map<String, String> = run {
    val props = Properties()
    val f = rootProject.file("key.properties")
    if (f.exists()) f.inputStream().use { props.load(it) }
    fun pick(key: String, env: String): String? = (props.getProperty(key) ?: System.getenv(env))?.takeIf { it.isNotBlank() }
    mapOf(
        "storeFile" to pick("storeFile", "ANDROID_KEYSTORE_PATH"),
        "storePassword" to pick("storePassword", "ANDROID_KEYSTORE_PASSWORD"),
        "keyAlias" to pick("keyAlias", "ANDROID_KEY_ALIAS"),
        "keyPassword" to pick("keyPassword", "ANDROID_KEY_PASSWORD"),
    ).filterValues { it != null }.mapValues { it.value!! }
}
val hasReleaseKey = releaseSigning.size == 4
val allowDebugSignedRelease = System.getenv("ALLOW_DEBUG_SIGNED_RELEASE") == "true"

gradle.taskGraph.whenReady {
    val releaseTask = allTasks.any { t -> t.project == project && t.name.contains("Release") && (t.name.startsWith("assemble") || t.name.startsWith("bundle") || t.name.startsWith("package")) }
    if (releaseTask && !hasReleaseKey && !allowDebugSignedRelease) {
        throw GradleException(
            "Release signing is not configured for ${android.namespace}. Missing: " +
                listOf("storeFile", "storePassword", "keyAlias", "keyPassword").filter { it !in releaseSigning }.joinToString() +
                ". Add android/key.properties or the ANDROID_KEYSTORE_* / ANDROID_KEY_* environment variables " +
                "(docs/CONFIGURATION.md → Release signing). For a local test APK only: ALLOW_DEBUG_SIGNED_RELEASE=true.",
        )
    }
}

android {
    // App ID chosen by the owner (docs/DECISIONS.md) — it can never change once published.
    namespace = "tz.co.roomofjeans.rider"
    compileSdk = maxOf(flutter.compileSdkVersion, 36)
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        // flutter_local_notifications uses java.time on older Android versions; the Navigation SDK needs the NIO libs.
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        applicationId = "tz.co.roomofjeans.rider"
        // The Google Navigation SDK (Maps §5) needs Android 7.0+.
        minSdk = maxOf(flutter.minSdkVersion, 24)
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        manifestPlaceholders["mapsApiKey"] = mapsApiKey()
    }

    signingConfigs {
        if (hasReleaseKey) {
            create("release") {
                storeFile = rootProject.file(releaseSigning.getValue("storeFile"))
                storePassword = releaseSigning.getValue("storePassword")
                keyAlias = releaseSigning.getValue("keyAlias")
                keyPassword = releaseSigning.getValue("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName(if (hasReleaseKey) "release" else "debug")
            // M10 §5: R8 shrinks and obfuscates the Java/Kotlin side; keep rules in proguard-rules.pro.
            // The Dart side is obfuscated by `flutter build … --obfuscate --split-debug-info=build/symbols`.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

// The Google Navigation SDK (google_navigation_flutter) bundles the Maps SDK; google_maps_flutter's
// play-services-maps would duplicate every com.google.android.gms.maps class (checkReleaseDuplicateClasses).
val mapsOnly = gradle.extra["mapsOnly"] as Boolean
if (!mapsOnly) {
    configurations.all {
        exclude(group = "com.google.android.gms", module = "play-services-maps")
    }
}

/**
 * The Navigation SDK and WebRTC (flutter_webrtc → io.github.webrtc-sdk:android, for LiveKit calls) both embed Chromium's
 * org.jni_zero runtime. The copies have the same API (Navigation's adds JniZeroJni), so the app keeps Navigation's and
 * this transform drops the org.jni_zero package from the WebRTC AAR — only on the app's runtime classpath (what gets packaged);
 * the flutter_webrtc plugin still compiles against the untouched AAR.
 */
val jniZeroStripped: Attribute<Boolean> = Attribute.of("roj.jniZeroStripped", Boolean::class.javaObjectType)
dependencies {
    attributesSchema { attribute(jniZeroStripped) }
    artifactTypes.maybeCreate("aar").attributes.attribute(jniZeroStripped, false)
    registerTransform(StripJniZeroFromWebrtc::class) {
        from.attribute(jniZeroStripped, false).attribute(ArtifactTypeDefinition.ARTIFACT_TYPE_ATTRIBUTE, "aar")
        to.attribute(jniZeroStripped, true).attribute(ArtifactTypeDefinition.ARTIFACT_TYPE_ATTRIBUTE, "aar")
    }
}
configurations.matching { it.name.endsWith("RuntimeClasspath") }.configureEach {
    if (!mapsOnly) attributes.attribute(jniZeroStripped, true)
}

dependencies {
    // 8.2 fixes the release startup crash in the Flutter plugin's 8.1 dependency (Google issue 586824094).
    if (!mapsOnly) implementation("com.google.android.libraries.navigation:navigation:8.2.0")
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs_nio:2.1.5")
}

abstract class StripJniZeroFromWebrtc : TransformAction<TransformParameters.None> {
    @get:InputArtifact
    abstract val inputArtifact: Provider<FileSystemLocation>

    override fun transform(outputs: TransformOutputs) {
        val input = inputArtifact.get().asFile
        // The WebRTC AAR is named android-<version>.aar (e.g. android-150.7871.09.aar).
        if (!Regex("""android-\d+\.\d+\.\d+\.aar""").matches(input.name)) {
            outputs.file(input)
            return
        }
        val output = outputs.file("stripped-${input.name}")
        ZipFile(input).use { aar ->
            ZipOutputStream(output.outputStream()).use { out ->
                for (entry in aar.entries()) {
                    val bytes = aar.getInputStream(entry).use { it.readBytes() }
                    out.putNextEntry(ZipEntry(entry.name))
                    out.write(if (entry.name == "classes.jar") stripJniZero(bytes) else bytes)
                    out.closeEntry()
                }
            }
        }
    }

    private fun stripJniZero(jar: ByteArray): ByteArray {
        val buffer = ByteArrayOutputStream()
        ZipInputStream(jar.inputStream()).use { zin ->
            ZipOutputStream(buffer).use { zout ->
                while (true) {
                    val entry = zin.nextEntry ?: break
                    if (entry.name.startsWith("org/jni_zero/")) continue
                    zout.putNextEntry(ZipEntry(entry.name))
                    zin.copyTo(zout)
                    zout.closeEntry()
                }
            }
        }
        return buffer.toByteArray()
    }
}
