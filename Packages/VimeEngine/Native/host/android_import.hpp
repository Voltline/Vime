#pragma once
#include "plist.hpp"
#include "registry.hpp"
#include <jni.h>
#include <optional>

namespace vime {
// The platform decoders are only used by the Android dictionary import
// command. No JVM references survive the call or the store transaction.
class AndroidImport {
    JNIEnv *env;
    std::string (*read)(JNIEnv *, jstring);
    jstring (*string)(JNIEnv *, const char *);

    template<typename T> T require(T value) {
        if (env->ExceptionCheck() || !value) throw VIME_INVALID_INPUT;
        return value;
    }
    std::string shift_jis(std::string_view bytes) {
        auto type = require(env->FindClass("java/lang/String"));
        auto init = require(env->GetMethodID(type, "<init>", "([BLjava/lang/String;)V"));
        auto raw = require(env->NewByteArray(jsize(bytes.size())));
        env->SetByteArrayRegion(raw, 0, jsize(bytes.size()), reinterpret_cast<const jbyte *>(bytes.data()));
        if (env->ExceptionCheck()) throw VIME_INVALID_INPUT;
        auto charset = require(env->NewStringUTF("Shift_JIS"));
        auto value = require(env->NewObject(type, init, raw, charset));
        auto decoded = read(env, static_cast<jstring>(value));
        // U+FFFD cannot originate in Shift_JIS, so it signals lossy decoding.
        if (decoded.find("�") != decoded.npos) throw VIME_INVALID_INPUT;
        return decoded;
    }

    static void entry(Registry &rows, const plist::Value::Map &row) {
        auto field = [&](const char *key) -> const std::string * {
            auto it = row.find(key);
            return it == row.end() ? nullptr : std::get_if<std::string>(&it->second.value);
        };
        auto key = field("shortcut"), word = field("phrase");
        if (!key || !word || !rows.append(*key, *word, false)) ++rows.skipped;
    }

    void xml(Registry &rows, const std::string &document) {
        // Accept Apple's public plist declaration, never an internal DTD.
        if (document.find("<!ENTITY") != document.npos) throw VIME_INVALID_INPUT;
        auto factory = require(env->FindClass("android/util/Xml"));
        auto make = require(env->GetStaticMethodID(factory, "newPullParser", "()Lorg/xmlpull/v1/XmlPullParser;"));
        auto parser = require(env->CallStaticObjectMethod(factory, make));
        auto cls = require(env->FindClass("org/xmlpull/v1/XmlPullParser"));
        auto setFeature = require(env->GetMethodID(cls, "setFeature", "(Ljava/lang/String;Z)V"));
        auto feature = require(env->NewStringUTF("http://xmlpull.org/v1/doc/features.html#process-docdecl"));
        env->CallVoidMethod(parser, setFeature, feature, JNI_FALSE);
        if (env->ExceptionCheck()) throw VIME_INVALID_INPUT;
        auto reader = require(env->FindClass("java/io/StringReader"));
        auto init = require(env->GetMethodID(reader, "<init>", "(Ljava/lang/String;)V"));
        auto source = require(string(env, document.c_str()));
        auto input = require(env->NewObject(reader, init, source));
        auto set = require(env->GetMethodID(cls, "setInput", "(Ljava/io/Reader;)V"));
        env->CallVoidMethod(parser, set, input);
        if (env->ExceptionCheck()) throw VIME_INVALID_INPUT;
        auto next = require(env->GetMethodID(cls, "next", "()I"));
        auto nextTag = require(env->GetMethodID(cls, "nextTag", "()I"));
        auto name = require(env->GetMethodID(cls, "getName", "()Ljava/lang/String;"));
        auto content = require(env->GetMethodID(cls, "nextText", "()Ljava/lang/String;"));
        auto field = [&](jmethodID method) {
            auto value = static_cast<jstring>(require(env->CallObjectMethod(parser, method)));
            auto result = read(env, value);
            env->DeleteLocalRef(value);
            return result;
        };
        constexpr int end_document = 1, start = 2, end = 3, whitespace = 4;
        size_t count = 0;
        auto tag = [&]() {
            if (++count > plist::max_objects) throw VIME_OUT_OF_RANGE;
            auto event = require(env->CallIntMethod(parser, nextTag));
            if (event != start && event != end) throw VIME_INVALID_INPUT;
            return (event == end ? "/" : "") + field(name);
        };
        if (tag() != "plist" || tag() != "array") throw VIME_INVALID_INPUT;
        for (auto item = tag(); item != "/array"; item = tag()) {
            if (item != "dict") throw VIME_INVALID_INPUT;
            plist::Value::Map row;
            for (auto label = tag(); label != "/dict"; label = tag()) {
                if (label != "key") throw VIME_INVALID_INPUT;
                auto key = field(content);
                auto type = tag();
                if (type != "string" && type != "integer" && type != "real" && type != "date" &&
                    type != "true" && type != "false" && type != "data") throw VIME_INVALID_INPUT;
                auto value = field(content);
                if (type == "string" && !row.emplace(key, plist::Value{std::move(value)}).second)
                    throw VIME_INVALID_INPUT;
            }
            entry(rows, row);
        }
        if (tag() != "/plist") throw VIME_INVALID_INPUT;
        for (;;) {
            auto event = require(env->CallIntMethod(parser, next));
            if (event == end_document) break;
            if (event != whitespace) throw VIME_INVALID_INPUT;
            auto get = require(env->GetMethodID(cls, "getText", "()Ljava/lang/String;"));
            if (!trimmed(field(get)).empty()) throw VIME_INVALID_INPUT;
        }
    }

public:
    AndroidImport(JNIEnv *e, std::string (*decode)(JNIEnv *, jstring),
                  jstring (*encode)(JNIEnv *, const char *)) : env(e), read(decode), string(encode) {}

    // Return JSON to the versioned archive reader. Other formats populate
    // the temporary registry directly, before any persistent edit.
    std::optional<std::string> parse(Registry &rows, const std::string &bytes) {
        if (rows.japanese && bytes.starts_with("bplist")) {
            auto root = plist::Reader(bytes).parse();
            for (auto &item : root.as<plist::Value::Array>()) entry(rows, item.as<plist::Value::Map>());
        } else {
            std::string doc;
            try { doc = decode_document(bytes); }
            catch (decltype(VIME_INVALID_INPUT) error) {
                if (!rows.japanese || error != VIME_INVALID_INPUT || bytes.starts_with("\xFF\xFE") ||
                    bytes.starts_with("\xFE\xFF") || bytes.starts_with("\xEF\xBB\xBF")) throw;
                doc = shift_jis(bytes);
            }
            auto pos = doc.find_first_not_of(" \n\r\t");
            if (pos == doc.npos) throw VIME_INVALID_INPUT;
            if (doc[pos] == '{') return doc;
            if (rows.japanese && doc[pos] == '<') {
                auto invalid = require(env->FindClass("org/xmlpull/v1/XmlPullParserException"));
                auto io = require(env->FindClass("java/io/IOException"));
                try { xml(rows, doc); }
                catch (...) {
                    if (env->ExceptionCheck()) {
                        auto error = env->ExceptionOccurred();
                        env->ExceptionClear();
                        if (!env->IsInstanceOf(error, invalid) && !env->IsInstanceOf(error, io)) env->Throw(error);
                    }
                    throw;
                }
            } else rows.parse_lines(doc);
        }
        if (rows.entries.empty()) throw VIME_INVALID_INPUT;
        return {};
    }
};
} // namespace vime
