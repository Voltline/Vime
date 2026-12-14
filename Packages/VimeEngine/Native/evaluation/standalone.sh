#!/usr/bin/env bash
# Run from the repository root. Use a new output directory for each run.
set -euo pipefail
if [[ $# -ne 1 || -e "$1" ]]; then
    echo "usage: standalone.sh new-output-directory" >&2
    exit 2
fi
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$1"
out=$(cd "$1" && pwd)
revision=$(git rev-parse HEAD)
printf '%s\n' "$revision" > "$out/revision"
sources=(Native)
options=(-DVIME_MODEL=OFF)
if [[ ${VIME_MODEL:-OFF} == ON ]]; then
    sources+=(Dependencies/VimeSentencePiece/Sources/CSentencePiece AndroidSupport/Sources/VimeMLRuntime)
    options=(-DVIME_MODEL=ON "-DVIME_MODEL_RESOURCES=${VIME_MODEL_RESOURCES:-}")
fi
git archive "$revision" -- "${sources[@]}" | tar -x -C "$out"
cd "$out"
# Only the selected native targets should contribute to the link maps.
cat > maps.cmake <<'CMAKE'
function(native_maps)
    foreach(target IN ITEMS vime-replay vime-host-tests vime-dictc vime-user)
        if(APPLE)
            target_link_options(${target} PRIVATE "LINKER:-map,${CMAKE_BINARY_DIR}/${target}.map")
        else()
            target_link_options(${target} PRIVATE "LINKER:-Map,${CMAKE_BINARY_DIR}/${target}.map")
        endif()
    endforeach()
endfunction()
cmake_language(DEFER CALL native_maps)
CMAKE
cmake -S Native -B build -DCMAKE_BUILD_TYPE=Release -DCMAKE_EXPORT_COMPILE_COMMANDS=ON \
    -DCMAKE_PROJECT_INCLUDE="$out/maps.cmake" --graphviz="$out/targets.dot" "${options[@]}"
cmake --build build -j 4 --verbose > build.log 2>&1 || { tail -40 build.log; exit 1; }
ctest --test-dir build --output-on-failure
python3 -B -m unittest discover -s Native/evaluation
python3 -B Native/evaluation/compare.py --native build/vime-replay build/demo.vdict > comparison.json
if [[ $(uname) == Darwin ]]; then
    xcrun swiftc -I Native/include Native/examples/swift/main.swift build/libvime.a -lc++ -o build/swift-demo
    build/swift-demo build/demo.vdict
    unset CC CXX
    xcrun swift package --package-path Native --scratch-path "$out/pm" show-dependencies --format json > swift-deps.json
    VIME_TEST_PACK="$out/build/demo.vdict" xcrun swift test --package-path Native --scratch-path "$out/pm" -j 4
fi
python3 -B "$here/standalone.py" "$out" | tee evidence.json
