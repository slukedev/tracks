# UniFFI's generated bindings call into the engine through JNA, which reflects on these.
-keep class com.sun.jna.** { *; }
-keep class * implements com.sun.jna.** { *; }
-keep class uniffi.tracks_engine.** { *; }
-dontwarn java.awt.**
-dontwarn com.sun.jna.**

# The bundled code reader finds its parts by name at run time.
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.gms.internal.mlkit_vision_barcode_bundled.** { *; }
-keep class com.google.android.gms.internal.mlkit_vision_common.** { *; }
