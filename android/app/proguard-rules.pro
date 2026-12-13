-keep class org.webrtc.** { *; }
# libwebrtc's native code looks these up by name when it loads; without them every session crashes.
-keep class org.jni_zero.** { *; }
-dontwarn org.jni_zero.JniZeroJni
-keep class farhand.v1.** { *; }
-dontwarn org.bouncycastle.**
-dontwarn org.slf4j.**
