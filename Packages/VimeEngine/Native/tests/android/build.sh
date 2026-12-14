#!/usr/bin/env bash
# Assemble a disposable controller test from a tracked client revision.
set -euo pipefail
parity=no
if [[ ${1:-} == --parity ]]; then parity=yes; shift; fi
if [[ $# -ne 5 && $# -ne 6 ]]; then
    echo "usage: build.sh [--parity] Vime-Android revision native-build full.vdict new-output-directory [model-directory]" >&2
    exit 2
fi
: "${ANDROID_NDK_HOME:?}" "${ANDROID_HOME:?}"
here=$(cd "$(dirname "$0")" && pwd)
revision=$(git -C "$1" rev-parse --verify "$2^{commit}")
cmake --build "$3" --target VimeEngine
mkdir "$5"
out=$(cd "$5" && pwd)
git -C "$1" archive "$revision" gradle gradlew gradle.properties settings.gradle.kts build.gradle.kts \
    app/build.gradle.kts app/proguard-rules.pro app/proguard-test.pro app/src/main | tar -x -C "$out"
main="$out/app/src/main"
assets="$main/assets/engine"
jni="$main/jniLibs/arm64-v8a"
mkdir "$assets"
mkdir -p "$jni" "$out/app/src/androidTest/java/com/voltline/vime"
if [[ $parity == yes ]]; then
    git -C "$1" archive "$revision" app/src/androidTest | tar -x -C "$out"
else
    cp "$here/../../android/NativeTransactions.kt" "$main/java/com/voltline/vime/engine/"
    cp "$here/NativeInstrumentation.kt" "$out/app/src/androidTest/java/com/voltline/vime/"
fi
cp "$3/host/libVimeEngine.so" "$jni/"
cp "$ANDROID_NDK_HOME"/toolchains/llvm/prebuilt/*/sysroot/usr/lib/aarch64-linux-android/libc++_shared.so "$jni/"
dictionary=$(cd "$(dirname "$4")" && pwd)/$(basename "$4")
models=()
if [[ $# == 6 ]]; then models=("$(cd "$6" && pwd)"); fi
python3 -B "$here/verify.py" --prepare "$assets" "$dictionary" ${models[@]+"${models[@]}"}
printf '%s\n' "$revision" > "$out/client-revision"
options=(--offline --max-workers=4)
if [[ $parity == yes ]]; then
    options+=(-PparityDevice=true)
else
# Configure the test application only in the disposable checkout.
cat >> "$out/app/build.gradle.kts" <<'GRADLE'

android {
    defaultConfig.testInstrumentationRunner = "com.voltline.vime.NativeInstrumentation"
    buildTypes.getByName("debug").applicationIdSuffix = ".nativeprobe"
}
GRADLE
fi
cd "$out"
./gradlew "${options[@]}" :app:assembleDebug :app:assembleDebugAndroidTest
python3 -B "$here/verify.py" "$out/app/build/outputs/apk/debug/app-debug.apk" \
    "$main/java/com/voltline/vime/engine/NativeEngine.kt" "$dictionary" ${models[@]+"${models[@]}"}
