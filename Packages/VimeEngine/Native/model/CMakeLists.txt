# Reuse the portable inference and tokenizer libraries without importing
# Swift packages, keyboard code or a legacy conversion engine.
set(VIME_SUPPORT_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../.." CACHE PATH "Root containing the portable libraries")
set(sp "${VIME_SUPPORT_ROOT}/Dependencies/VimeSentencePiece/Sources/CSentencePiece")
set(runtime "${VIME_SUPPORT_ROOT}/AndroidSupport/Sources/VimeMLRuntime")
file(GLOB_RECURSE vendor_sources CONFIGURE_DEPENDS "${sp}/vendor/*.cc")
add_library(vime-tokenizer STATIC "${sp}/Bridge.cc" ${vendor_sources})
target_compile_features(vime-tokenizer PRIVATE cxx_std_17)
target_include_directories(vime-tokenizer PUBLIC "${sp}/include" PRIVATE
    "${sp}/vendor" "${sp}/vendor/src" "${sp}/vendor/src/builtin_pb"
    "${sp}/vendor/third_party" "${sp}/vendor/third_party/protobuf-lite")
target_compile_definitions(vime-tokenizer PRIVATE HAVE_PTHREAD=1 _USE_INTERNAL_STRING_VIEW DISABLE_EMBEDDED_DATA)

if(ANDROID)
    target_link_libraries(vime-tokenizer PRIVATE log)
endif()

add_library(vime-model STATIC scorer.cpp "${runtime}/VimeMLRuntime.cpp")
target_compile_features(vime-model PRIVATE cxx_std_20)
target_include_directories(vime-model PRIVATE "${runtime}/include" PUBLIC include)
target_compile_definitions(vime-model PUBLIC VIME_MODEL=1)
target_link_libraries(vime-model PRIVATE vime-tokenizer PUBLIC vime)
set_target_properties(vime-tokenizer vime-model PROPERTIES POSITION_INDEPENDENT_CODE ON)
