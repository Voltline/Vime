#pragma once
#include <jni.h>
#include <array>
#include <cmath>
#include <optional>
#include "android_commands.hpp"
#include "plist.hpp"

namespace vime {
// Use Android's own JSON parser. All refs are local to one JNI call; drop
// each point array as it is consumed, including long glide traces.
class AndroidJSON {
    JNIEnv *env;
    jclass object_type, array_type;
    jmethodID object_value, array_value, length, list, coordinate;

    template<class T> T require(T value) {
        if (env->ExceptionCheck() || !value) throw VIME_INVALID_INPUT;
        return value;
    }
    jmethodID method(jclass type, const char *name, const char *signature) {
        return require(env->GetMethodID(type, name, signature));
    }
    jobject field(jobject obj, jmethodID id, const char *key) {
        auto label = require(env->NewStringUTF(key));
        auto value = env->CallObjectMethod(obj, id, label);
        env->DeleteLocalRef(label);
        return require(value);
    }
    int size(jobject array) {
        int n = env->CallIntMethod(array, length);
        if (env->ExceptionCheck()) throw VIME_INVALID_INPUT;
        return n;
    }
    float number(jobject array, int i) {
        auto n = env->CallDoubleMethod(array, coordinate, i);
        if (env->ExceptionCheck() || !std::isfinite(n) || std::abs(n) > 1000000) throw VIME_INVALID_INPUT;
        return float(n);
    }
    vime_point point(jobject pair) {
        if (size(pair) != 2) throw VIME_INVALID_INPUT;
        vime_point value{number(pair, 0), number(pair, 1)};
        env->DeleteLocalRef(pair);
        return value;
    }

public:
    jobject root;
    AndroidJSON(JNIEnv *e, jstring json, int limit = 256 * 1024) : env(e) {
        if (!json || env->GetStringLength(json) > limit) throw VIME_INVALID_INPUT;
        object_type = require(env->FindClass("org/json/JSONObject"));
        auto init = method(object_type, "<init>", "(Ljava/lang/String;)V");
        root = env->NewObject(object_type, init, json);
        if (env->ExceptionCheck()) {
            auto error = env->ExceptionOccurred();
            env->ExceptionClear();
            auto invalid = require(env->FindClass("org/json/JSONException"));
            if (!env->IsInstanceOf(error, invalid)) env->Throw(error);
            throw VIME_INVALID_INPUT;
        }
        require(root);
    }

    jstring string(const char *key) {
        auto get = method(object_type, "opt", "(Ljava/lang/String;)Ljava/lang/Object;");
        auto value = field(root, get, key);
        if (!env->IsInstanceOf(value, require(env->FindClass("java/lang/String")))) throw VIME_INVALID_INPUT;
        return static_cast<jstring>(value);
    }

    bool boolean(jobject obj, const char *key, bool fallback = false) {
        auto get = method(object_type, "optBoolean", "(Ljava/lang/String;Z)Z");
        auto label = require(env->NewStringUTF(key));
        auto value = env->CallBooleanMethod(obj, get, label, jboolean(fallback));
        env->DeleteLocalRef(label);
        if (env->ExceptionCheck()) throw VIME_INVALID_INPUT;
        return value;
    }

    using Text = std::string (*)(JNIEnv *, jstring);
    jobject optional_object(const char *key) {
        auto get = method(object_type, "optJSONObject", "(Ljava/lang/String;)Lorg/json/JSONObject;");
        auto label = require(env->NewStringUTF(key));
        auto obj = env->CallObjectMethod(root, get, label);
        env->DeleteLocalRef(label);
        if (env->ExceptionCheck()) throw VIME_INVALID_INPUT;
        return obj;
    }

    std::optional<std::string> optional_string(jobject object, const char *name, Text text) {
        if (!object) return {};
        auto get = method(object_type, "opt", "(Ljava/lang/String;)Ljava/lang/Object;");
        auto label = require(env->NewStringUTF(name));
        auto value = env->CallObjectMethod(object, get, label);
        env->DeleteLocalRef(label);
        if (env->ExceptionCheck()) throw VIME_INVALID_INPUT;
        if (!value) return {};
        auto type = require(env->FindClass("java/lang/String"));
        bool valid = env->IsInstanceOf(value, type);
        env->DeleteLocalRef(type);
        if (!valid) throw VIME_INVALID_INPUT;
        auto string = text(env, static_cast<jstring>(value));
        env->DeleteLocalRef(value);
        return string;
    }

    std::optional<int> optional_int(jobject object, const char *name) {
        if (!object) return {};
        auto has = method(object_type, "has", "(Ljava/lang/String;)Z");
        auto label = require(env->NewStringUTF(name));
        bool present = env->CallBooleanMethod(object, has, label);
        if (env->ExceptionCheck()) {
            env->DeleteLocalRef(label);
            throw VIME_INVALID_INPUT;
        }
        if (!present) {
            env->DeleteLocalRef(label);
            return {};
        }
        auto get = method(object_type, "optInt", "(Ljava/lang/String;I)I");
        int value = env->CallIntMethod(object, get, label, 0);
        env->DeleteLocalRef(label);
        if (env->ExceptionCheck()) throw VIME_INVALID_INPUT;
        return value;
    }

    std::string keys(vime_host *host, Text text) {
        SwipeMap custom;
        if (auto swipes = optional_object("swipes")) {
            for (char key = 'a'; key <= 'z'; ++key) {
                char name[] = {key, 0};
                if (auto value = optional_string(swipes, name, text)) custom.emplace(key, std::move(*value));
            }
        }
        return key_info(host, custom, boolean(root, "address"));
    }

    int preferences(Text text) {
        auto get = method(object_type, "optJSONObject", "(Ljava/lang/String;)Lorg/json/JSONObject;");
        auto flags = field(root, get, "bool");
        int bits = 0;
        auto apply = [&](const char *key, int bit, bool fallback = false) {
            if (boolean(flags, key, fallback)) bits |= bit;
        };
        apply("vime.liveConversion", VIME_PREF_LIVE);
        apply("vime.undoConversionOnBackspace", VIME_PREF_UNDO_CONVERSION);
        apply("vime.phraseSuggestions", VIME_PREF_SUGGESTIONS, true);
        if (!boolean(flags, "vime.japaneseNumberForms", false)) bits |= VIME_PREF_NO_JA_NUMBERS;
        if (!boolean(flags, "vime.chineseRadicalLookup", true)) bits |= VIME_PREF_NO_RADICAL;
        if (!boolean(flags, "vime.koreanEnglish", true)) bits |= VIME_PREF_KOREAN_ONLY;
        apply("vime.fullWidthSpace", VIME_PREF_WIDE_SPACE);
        apply("vime.traditionalChinese", VIME_PREF_TRADITIONAL);
        apply("vime.traditionalChineseTraditionalLayouts", VIME_PREF_TRADITIONAL_LAYOUTS, true);
        apply("vime.taiwanTraditional", VIME_PREF_TAIWAN);
        apply("vime.fuzzyRetroflex", VIME_PREF_RETROFLEX);
        apply("vime.fuzzyNasal", VIME_PREF_NASAL);
        apply("vime.fuzzyInitials", VIME_PREF_INITIALS);
        apply("vime.correctionSpellingHints", VIME_PREF_SPELLING);
        apply("vime.pinyinLookupInJapanese", VIME_PREF_PINYIN_KANJI, true);
        apply("vime.katakanaEnglish", VIME_PREF_KATAKANA, true);
        if (!boolean(flags, "vime.chinesePunctuation", true)) bits |= VIME_PREF_ASCII_CHINESE;
        if (!boolean(flags, "vime.japaneseFullWidthSymbols", true)) bits |= VIME_PREF_ASCII_JAPANESE;
        if (auto marks = optional_string(optional_object("string"), "vime.japanesePunctuation", text)) {
            if (*marks == "，。" || *marks == "，．") bits |= VIME_PREF_JA_COMMA;
            if (*marks == "、．" || *marks == "，．") bits |= VIME_PREF_JA_PERIOD;
        }
        if (optional_string(root, "region", text) == "CN" ||
            optional_string(root, "storefront", text) == "CHN" ||
            optional_string(optional_object("string"), "vime.storefront.country", text) == "CHN")
            bits |= VIME_PREF_REGION_CN;
        return bits;
    }

    std::pair<bool, bool> model_preferences(Text text) {
        auto get = method(object_type, "optJSONObject", "(Ljava/lang/String;)Lorg/json/JSONObject;");
        auto flags = field(root, get, "bool");
        const bool zh = boolean(flags, "vime.chineseLanguageModel", true);
        auto ranking = optional_string(optional_object("string"), "vime.candidateRanking", text);
        const bool ja = !ranking || *ranking == "languageModel";
        return {zh, ja};
    }

    double scalar(jobject obj, const char *key, double fallback = NAN) {
        auto get = method(object_type, "optDouble", "(Ljava/lang/String;D)D");
        auto label = require(env->NewStringUTF(key));
        auto n = env->CallDoubleMethod(obj, get, label, fallback);
        env->DeleteLocalRef(label);
        if (env->ExceptionCheck() || !std::isfinite(n) || std::abs(n) > 1000000) throw VIME_INVALID_INPUT;
        return n;
    }
    char32_t letter(jobject obj, const char *name, Text text) {
        auto value = optional_string(obj, name, text);
        std::u32string chars;
        if (!value || !decode(*value, chars) || chars.size() != 1 || chars.front() < 32) throw VIME_INVALID_INPUT;
        return chars.front();
    }
    void arrays() {
        array_type = require(env->FindClass("org/json/JSONArray"));
        array_value = method(object_type, "optJSONArray", "(Ljava/lang/String;)Lorg/json/JSONArray;");
        length = method(array_type, "length", "()I");
        coordinate = method(array_type, "optDouble", "(I)D");
    }
    // Convert only JSON-compatible property list values. Drop Java local
    // references as each collection member is consumed.
    plist::Value properties(jobject obj, Text text) {
        arrays();
        auto json_string = require(env->FindClass("java/lang/String"));
        auto number_type = require(env->FindClass("java/lang/Number"));
        auto boolean_type = require(env->FindClass("java/lang/Boolean"));
        auto bool_value = method(boolean_type, "booleanValue", "()Z");
        auto number_text = method(number_type, "toString", "()Ljava/lang/String;");
        auto names = method(object_type, "names", "()Lorg/json/JSONArray;");
        auto get = method(object_type, "opt", "(Ljava/lang/String;)Ljava/lang/Object;");
        auto at = method(array_type, "opt", "(I)Ljava/lang/Object;");
        size_t visited = 0;
        auto value = [&](auto &&self, jobject item, unsigned depth) -> plist::Value {
            require(item);
            if (depth > 24 || ++visited > plist::max_objects) throw VIME_INVALID_INPUT;
            if (env->IsInstanceOf(item, json_string)) return {text(env, static_cast<jstring>(item))};
            if (env->IsInstanceOf(item, boolean_type)) {
                bool flag = env->CallBooleanMethod(item, bool_value);
                if (env->ExceptionCheck()) throw VIME_INVALID_INPUT;
                return {flag};
            }
            if (env->IsInstanceOf(item, number_type)) {
                auto str = static_cast<jstring>(require(env->CallObjectMethod(item, number_text)));
                auto raw = text(env, str);
                env->DeleteLocalRef(str);
                int64_t integer = 0;
                auto end = raw.data() + raw.size();
                auto parsed = std::from_chars(raw.data(), end, integer);
                if (parsed.ec == std::errc{} && parsed.ptr == end) return {integer};
                auto number = env->CallDoubleMethod(item, method(number_type, "doubleValue", "()D"));
                if (env->ExceptionCheck() || !std::isfinite(number)) throw VIME_INVALID_INPUT;
                return {double(number)};
            }
            if (env->IsInstanceOf(item, array_type)) {
                plist::Value::Array array;
                auto count = size(item);
                for (int i = 0; i < count; ++i) {
                    auto child = require(env->CallObjectMethod(item, at, i));
                    array.push_back(self(self, child, depth + 1));
                    env->DeleteLocalRef(child);
                }
                return {std::move(array)};
            }
            if (!env->IsInstanceOf(item, object_type)) throw VIME_INVALID_INPUT;
            auto labels = env->CallObjectMethod(item, names);
            if (env->ExceptionCheck()) throw VIME_INVALID_INPUT;
            plist::Value::Map fields;
            if (!labels) return {std::move(fields)};
            auto count = size(labels);
            for (int i = 0; i < count; ++i) {
                auto label = static_cast<jstring>(require(env->CallObjectMethod(labels, at, i)));
                auto child = require(env->CallObjectMethod(item, get, label));
                fields.emplace(text(env, label), self(self, child, depth + 1));
                env->DeleteLocalRef(child);
                env->DeleteLocalRef(label);
            }
            env->DeleteLocalRef(labels);
            return {std::move(fields)};
        };
        return value(value, obj, 0);
    }

    void registrations(Registry &out, Text text) {
        if (scalar(root, "version") != 1) throw VIME_INVALID_INPUT;
        arrays();
        auto entries = field(root, array_value, "entries");
        auto n = size(entries);
        if (n > 1024) throw VIME_OUT_OF_RANGE;
        auto at = method(array_type, "optJSONObject", "(I)Lorg/json/JSONObject;");
        for (int i = 0; i < n; ++i) {
            auto obj = require(env->CallObjectMethod(entries, at, i));
            auto reading = optional_string(obj, out.japanese ? "reading" : "pinyin", text);
            auto surface = optional_string(obj, out.japanese ? "surface" : "text", text);
            auto id = optional_string(obj, "id", text).value_or("");
            auto kind = out.japanese ? optional_string(obj, "kind", text).value_or("") : "word";
            env->DeleteLocalRef(obj);
            if (!reading || !surface || (kind != "word" && kind != "shortcut") ||
                !out.append(*reading, *surface, kind == "shortcut", std::move(id))) throw VIME_INVALID_INPUT;
        }
    }
    std::string tap(vime_host *host, Text text, bool finished) {
        arrays();
        auto x = scalar(root, "x"), y = scalar(root, "y");
        auto name = optional_string(root, "bucket", text);
        unsigned bucket = name == "oneHandedLeft" ? 2 : name == "oneHandedRight" ? 3 :
                          name == "landscape" || (!name && boolean(root, "landscape")) ? 1 : 0;
        if (boolean(root, "prolonged")) bucket |= 4;
        if (boolean(root, "pad")) bucket |= 8;
        if (finished) {
            auto body = field(root, array_value, "body");
            if (size(body) != 4) throw VIME_INVALID_INPUT;
            KeyBody key{letter(root, "letter", text), number(body, 0), number(body, 1), number(body, 2), number(body, 3)};
            if (key.w < 1 || key.h < 1) throw VIME_INVALID_INPUT;
            bool assigned = letter(root, "raw", text) != key.letter || boolean(root, "calibrated") ||
                            boolean(root, "corrected");
            record_tap(host, {x, y, bucket, key, assigned});
            return "{}";
        }
        auto raw = letter(root, "touched", text);
        auto bodies = field(root, array_value, "keys");
        auto n = size(bodies);
        if (n < 1 || n > 64) throw VIME_INVALID_INPUT;
        auto at = method(array_type, "optJSONObject", "(I)Lorg/json/JSONObject;");
        std::vector<KeyBody> keys;
        for (int i = 0; i < n; ++i) {
            auto obj = require(env->CallObjectMethod(bodies, at, i));
            KeyBody key{letter(obj, "l", text), scalar(obj, "x"), scalar(obj, "y"), scalar(obj, "w"), scalar(obj, "h")};
            env->DeleteLocalRef(obj);
            if (key.w >= 1 && key.h >= 1) keys.push_back(key);
        }
        return resolve_tap(host, x, y, bucket, raw, keys, boolean(root, "prior"),
                           optional_string(root, "held", text).value_or(""), int(scalar(root, "iki", -1)));
    }

    std::string glide(const vime_host *host) {
        arrays();
        object_value = method(object_type, "optJSONObject", "(Ljava/lang/String;)Lorg/json/JSONObject;");
        list = method(array_type, "optJSONArray", "(I)Lorg/json/JSONArray;");
        auto letters = field(root, object_value, "keys");
        auto points = field(root, array_value, "points");
        auto scale = point(field(root, array_value, "size"));
        auto n = size(points);
        if (n < 2 || n > 2048 || scale.x < 0.01f || scale.y < 0.01f) throw VIME_INVALID_INPUT;
        std::array<vime_point, 26> keys;
        for (int i = 0; i < 26; ++i) {
            const char key[] = {char('a' + i), 0};
            keys[i] = point(field(letters, array_value, key));
        }
        auto origin = keys['q' - 'a'];
        auto normalize = [&](vime_point p) {
            return vime_point{(p.x - origin.x) / scale.x, (p.y - origin.y) / scale.y};
        };
        for (auto &key : keys) key = normalize(key);
        std::vector<vime_point> path;
        path.reserve(n);
        for (int i = 0; i < n; ++i)
            path.push_back(normalize(point(require(env->CallObjectMethod(points, list, i)))));
        return glide_words(host, path, keys.data());
    }
};
} // namespace vime
