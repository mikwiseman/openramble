# Keep JNI native methods and bridge class intact
-keep class com.waiwai.openramble.engine.NativeBridge { *; }
-keepclasseswithmembernames class * {
    native <methods>;
}

# Keep kotlinx.serialization models
-keepattributes *Annotation*, InnerClasses
-dontnote kotlinx.serialization.AnnotationsKt
-keepclassmembers class kotlinx.serialization.json.** {
    *** Companion;
}
-keepclasseswithmembers class kotlinx.serialization.json.** {
    kotlinx.serialization.KSerializer serializer(...);
}
-keep,includedescriptorclasses class com.waiwai.openramble.**$$serializer { *; }
-keepclassmembers class com.waiwai.openramble.** {
    *** Companion;
}
-keepclasseswithmembers class com.waiwai.openramble.** {
    kotlinx.serialization.KSerializer serializer(...);
}
