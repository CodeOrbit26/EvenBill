# Keep Android Credential Manager & Google Identity classes intact if R8 minification is enabled
-keep class androidx.credentials.** { *; }
-keep class com.google.android.libraries.identity.googleid.** { *; }
-keep class com.google.android.gms.auth.** { *; }
-keep class io.flutter.plugins.googlesignin.** { *; }

# Keep flutter_webrtc / org.webrtc JNI callbacks & peer connection classes intact
-keep class org.webrtc.** { *; }
-keep class com.cloudwebrtc.webrtc.** { *; }
