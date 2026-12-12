# R8 keep rules for release builds (M10 §5). Flutter's Gradle plugin already keeps the embedding and registered
# plugins; these cover the reflection the plugins' native libraries do. When a release build crashes but debug
# doesn't, look for a ClassNotFoundException / NoSuchMethodError in `adb logcat` and add the class here.

# Flutter deferred components reference Play Core, which we don't ship.
-dontwarn com.google.android.play.core.**

# Firebase Cloud Messaging (push) — the service and its registrar are found by reflection.
-keep class com.google.firebase.** { *; }
-keep class com.google.android.gms.** { *; }
-dontwarn com.google.firebase.**

# flutter_local_notifications serialises scheduled notifications with Gson.
-keep class com.dexterous.** { *; }
-keepattributes Signature, *Annotation*
-keep class * extends com.google.gson.TypeAdapter
-keep class * implements com.google.gson.TypeAdapterFactory
-keep class * implements com.google.gson.JsonSerializer
-keep class * implements com.google.gson.JsonDeserializer
-keepclassmembers,allowobfuscation class * { @com.google.gson.annotations.SerializedName <fields>; }

# Google Maps SDK.
-keep class com.google.android.gms.maps.** { *; }
-keep interface com.google.android.gms.maps.** { *; }

# LiveKit / WebRTC (in-app calls): JNI looks these up by name.
-keep class org.webrtc.** { *; }
-dontwarn org.webrtc.**
-keep class io.livekit.** { *; }
-dontwarn io.livekit.**

# flutter_callkit_incoming (ringing screen for calls) — Gson models and its broadcast receivers.
-keep class com.hiennv.flutter_callkit_incoming.** { *; }

# just_audio / ExoPlayer (alert sounds, video).
-keep class androidx.media3.** { *; }
-dontwarn androidx.media3.**

# flutter_secure_storage (Android Keystore / Tink).
-keep class com.it_nomads.fluttersecurestorage.** { *; }
-dontwarn com.google.crypto.tink.**
-dontwarn com.google.errorprone.annotations.**
-dontwarn javax.annotation.**

# Keep line numbers so Sentry stack traces stay readable (upload the mapping file with each release).
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile

# Rider app only — Google Navigation SDK (in-app turn-by-turn) and the battery-guide channel.
-keep class com.google.android.libraries.navigation.** { *; }
-keep class com.google.android.libraries.mapsplatform.** { *; }
-dontwarn com.google.android.libraries.navigation.**
-keep class tz.co.roomofjeans.rider.MainActivity { *; }
