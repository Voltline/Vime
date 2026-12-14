#include <jni.h>
#include <vime/vime.h>
#include <cstring>
#include <memory>

namespace {
class Bytes {
public:
    Bytes(JNIEnv *env, jbyteArray array) : env(env), array(array),
        data(env->GetByteArrayElements(array, nullptr)) {}
    ~Bytes() {
        if (data) env->ReleaseByteArrayElements(array, data, JNI_ABORT);
    }
    Bytes(const Bytes &) = delete;
    Bytes &operator=(const Bytes &) = delete;
    JNIEnv *env;
    jbyteArray array;
    jbyte *data;
};
}

// One-shot example. Real hosts should retain a dictionary and a session per field.
// Use byte arrays to avoid JNI modified UTF-8 for supplementary characters.
extern "C" JNIEXPORT jobjectArray JNICALL Java_vime_Demo_convert(
    JNIEnv *env, jobject, jbyteArray dict, jint language, jbyteArray keys, jint range) {
    if (!dict || !keys || range < 0) return nullptr;
    vime_dictionary *dictionary = nullptr;
    {
        Bytes bytes(env, dict);
        if (!bytes.data || vime_dictionary_open(reinterpret_cast<uint8_t *>(bytes.data),
            env->GetArrayLength(dict), &dictionary) != VIME_OK) return nullptr;
    }
    vime_session *s = nullptr;
    const auto status = vime_session_create(dictionary, language, &s);
    vime_dictionary_close(dictionary);
    if (status != VIME_OK) return nullptr;
    std::unique_ptr<vime_session, decltype(&vime_session_destroy)> session(s, vime_session_destroy);
    {
        Bytes input(env, keys);
        if (!input.data || vime_type(s, reinterpret_cast<char *>(input.data),
            env->GetArrayLength(keys)) != VIME_OK) return nullptr;
    }
    vime_candidate top{};
    const char *commit = nullptr;
    if (vime_set_range(s, range) != VIME_OK || vime_candidate_at(s, 0, &top) != VIME_OK ||
        vime_select(s, top.revision, top.index, &commit) != VIME_OK) return nullptr;

    auto cls = env->FindClass("[B");
    if (!cls) return nullptr;
    auto result = env->NewObjectArray(2, cls, nullptr);
    if (!result) return nullptr;
    const char *values[] = {commit, vime_preedit(s)};
    for (int i = 0; i < 2; ++i) {
        const auto length = static_cast<jsize>(std::strlen(values[i]));
        auto value = env->NewByteArray(length);
        if (!value) return nullptr;
        env->SetByteArrayRegion(value, 0, length, reinterpret_cast<const jbyte *>(values[i]));
        if (env->ExceptionCheck()) return nullptr;
        env->SetObjectArrayElement(result, i, value);
        if (env->ExceptionCheck()) return nullptr;
    }
    return result;
}
