# sherpa-onnx ("Hey Pasiphae"): its native code reads these classes' fields by
# name over JNI, so the shrinker must not rename or remove anything in them.
-keep class com.k2fsa.sherpa.onnx.** { *; }
-keepclassmembers class com.k2fsa.sherpa.onnx.** { *; }
