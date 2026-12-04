# Keep JNI entry points registered via RegisterNatives in libopencode_core.so.
-keep class ai.opencode.core.native.Native {
    native <methods>;
}
