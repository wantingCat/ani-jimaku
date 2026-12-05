# Preserve media_kit / libmpv & Dart JNI native bridge classes under R8 release shrinking
-keep class com.alexmercerind.** { *; }
-dontwarn com.alexmercerind.**
-keep class com.github.dart_lang.jni.** { *; }
-dontwarn com.github.dart_lang.jni.**
