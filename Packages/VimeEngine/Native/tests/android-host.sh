#!/bin/bash
set -euo pipefail
if [[ $# -ne 3 ]]; then
    echo "usage: $0 android-build-directory full.vdict NativeEngine.kt" >&2
    exit 2
fi
: "${ANDROID_SERIAL:?set the target test emulator serial}"
: "${ANDROID_HOME:?set the SDK path}" "${ANDROID_NDK_HOME:?set the NDK path}"
native=$(cd "$(dirname "$0")/.." && pwd)
build=$1
android="$ANDROID_HOME/platforms/android-36/android.jar"
tools="$ANDROID_HOME/build-tools/36.1.0"
cmake --build "$build" --target VimeEngine
classpath="$android:$build/decl.jar"
jars=("$build/decl.jar")
if [[ -n ${KOTLIN_COMPILER_CP:-} ]]; then
    : "${KOTLIN_STDLIB:?point to the matching kotlin-stdlib jar}"
    java -cp "$KOTLIN_COMPILER_CP" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -language-version 2.2 -no-stdlib -no-reflect \
        -classpath "$KOTLIN_STDLIB" -d "$build/decl.jar" "$3"
    classpath="$classpath:$KOTLIN_STDLIB"
    jars+=("$KOTLIN_STDLIB")
else
    kotlinc -language-version 2.2 "$3" -include-runtime -d "$build/decl.jar"
fi
javac --release 17 -cp "$classpath" -d "$build" "$native/tests/AndroidHost.java"
"$tools/d8" --min-api 28 --lib "$android" --output "$build/probe.jar" "$build/AndroidHost.class" "${jars[@]}"
adb_test() { adb -s "$ANDROID_SERIAL" "$@"; }
remote=$(adb_test shell mktemp -d /data/local/tmp/vime-host.XXXXXXXX)
[[ $remote =~ ^/data/local/tmp/vime-host\.[[:alnum:]]{8}$ ]] || exit 1
cleanup() {
    adb_test shell rm -f "$remote/probe.jar" "$remote/libVimeEngine.so" "$remote/native.vdict" "$remote/libc++_shared.so" "$remote/vime-native.validation" "$remote/native.vusr" "$remote/native.vusr.lock" "$remote/native.vusr.touch"
    adb_test shell rmdir "$remote"
}
trap cleanup EXIT
adb_test push "$2" "$remote/native.vdict"
adb_test push "$ANDROID_NDK_HOME"/toolchains/llvm/prebuilt/*/sysroot/usr/lib/aarch64-linux-android/libc++_shared.so "$remote/libc++_shared.so"
adb_test push "$build/host/libVimeEngine.so" "$remote/libVimeEngine.so"
adb_test push "$build/probe.jar" "$remote/probe.jar"
adb_test shell chmod 444 "$remote/probe.jar"
adb_test shell "CLASSPATH=$remote/probe.jar LD_LIBRARY_PATH=$remote app_process -Djava.library.path=$remote /system/bin AndroidHost $remote"
