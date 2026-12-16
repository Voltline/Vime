#include <jni.h>
#include <vime/host.h>
#include "dictionary.hpp"
#include "english.hpp"
#include "android_json.hpp"
#include "android_import.hpp"
#include "calculation.hpp"
#include "interchange.hpp"
#include "backup_keys.hpp"
#if defined(VIME_MODEL) && defined(__ANDROID__)
#include "android_rank.hpp"
#include <charconv>
#endif
#include <ctime>
#include <mutex>
#include <sys/stat.h>

namespace {
using Host = std::unique_ptr<vime_host, decltype(&vime_host_close)>;
Host current{nullptr, vime_host_close};
std::mutex owner;
// The Android controller announces the next field's privacy before startInput.
// Consume that announcement once, never carry it across actual key events.
bool pending_learning = false;
std::string cache_directory;

// JNI modified UTF-8 encodes surrogate halves independently. Convert from
// the UTF-16 API instead, including supplementary emoji and CJK characters.
std::string text(JNIEnv *env, jstring value) {
    if (!value) return {};
    auto length = env->GetStringLength(value);
    std::vector<jchar> chars(length);
    if (length) env->GetStringRegion(value, 0, length, chars.data());
    if (env->ExceptionCheck()) throw VIME_INVALID_INPUT;
    std::u32string scalars;
    for (size_t i = 0; i < chars.size(); ++i) {
        char32_t c = chars[i];
        if (c >= 0xd800 && c <= 0xdbff) {
            if (++i == chars.size() || chars[i] < 0xdc00 || chars[i] > 0xdfff) throw VIME_INVALID_INPUT;
            c = 0x10000 + ((c - 0xd800) << 10) + chars[i] - 0xdc00;
        } else if (!c || (c >= 0xdc00 && c <= 0xdfff)) throw VIME_INVALID_INPUT;
        scalars.push_back(c);
    }
    return vime::encode(scalars);
}

jstring result(JNIEnv *env, const char *json) {
    std::u32string decoded;
    if (!json) return env->NewStringUTF("{}");
    std::string_view data(json);
    std::u32string part;
    while (!data.empty()) {
        const auto end = data.find_first_of("\r\n\t");
        auto &target = decoded.empty() ? decoded : part;
        if (!vime::decode(data.substr(0, end), target)) return env->NewStringUTF("{}");
        if (&target != &decoded) decoded += part;
        if (end == data.npos) break;
        decoded += data[end];
        data.remove_prefix(end + 1);
    }
    std::vector<jchar> units;
    for (auto code : decoded) {
        if (code > 0xffff) {
            code -= 0x10000;
            units.push_back(jchar(0xd800 + (code >> 10)));
            code = 0xdc00 + (code & 1023);
        }
        units.push_back(jchar(code));
    }
    return env->NewString(units.data(), jsize(units.size()));
}

std::vector<std::string> graphemes(JNIEnv *env, std::string_view utf8) {
    if (utf8.empty()) return {};
    auto source = result(env, std::string(utf8).c_str());
    if (!source || env->ExceptionCheck()) throw VIME_INVALID_INPUT;
    auto cls = env->FindClass("android/icu/text/BreakIterator");
    if (!cls) throw VIME_INVALID_INPUT;
    auto factory = env->GetStaticMethodID(cls, "getCharacterInstance", "()Landroid/icu/text/BreakIterator;");
    if (!factory) throw VIME_INVALID_INPUT;
    auto iterator = env->CallStaticObjectMethod(cls, factory);
    if (!iterator || env->ExceptionCheck()) throw VIME_INVALID_INPUT;
    auto set = env->GetMethodID(cls, "setText", "(Ljava/lang/String;)V");
    if (!set) throw VIME_INVALID_INPUT;
    env->CallVoidMethod(iterator, set, source);
    if (env->ExceptionCheck()) throw VIME_INVALID_INPUT;
    auto next = env->GetMethodID(cls, "next", "()I");
    if (!next) throw VIME_INVALID_INPUT;
    int offset = 0;
    std::vector<std::string> clusters;
    while (!utf8.empty()) {
        int end = env->CallIntMethod(iterator, next);
        if (env->ExceptionCheck() || end <= offset) throw VIME_INVALID_INPUT;
        size_t bytes = 0;
        while (offset < end && bytes < utf8.size()) {
            uint8_t lead = utf8[bytes];
            bytes += lead < 0x80 ? 1 : lead < 0xe0 ? 2 : lead < 0xf0 ? 3 : 4;
            offset += lead >= 0xf0 ? 2 : 1;
        }
        if (offset != end || bytes > utf8.size()) throw VIME_INVALID_INPUT;
        clusters.emplace_back(utf8.substr(0, bytes));
        utf8.remove_prefix(bytes);
    }
    return clusters;
}

void read_archive(JNIEnv *env, vime::Registry &target, std::string data) {
    if (data.size() > 1024 * 1024) throw VIME_OUT_OF_RANGE;
    if (data.find('\0') != data.npos) throw VIME_INVALID_INPUT;
    // JSON control characters are only legal as whitespace outside strings.
    for (auto &ch : data) if (ch == '\r' || ch == '\n' || ch == '\t') ch = ' ';
    auto raw = result(env, data.c_str());
    if (!raw) throw VIME_INVALID_INPUT;
    vime::AndroidJSON(env, raw, 1024 * 1024).registrations(target, text);
    env->DeleteLocalRef(raw);
}

bool archive_date(std::string_view timestamp) {
    if (timestamp.size() != 20) return false;
    std::tm parsed{};
    std::string raw(timestamp);
    auto end = strptime(raw.c_str(), "%Y-%m-%dT%H:%M:%SZ", &parsed);
    return end && *end == 0 && vime::valid_date((parsed.tm_year + 1900) * 10000 +
        (parsed.tm_mon + 1) * 100 + parsed.tm_mday);
}

std::string settings_archive(JNIEnv *env, vime_host *host, int command, jstring argument) {
    using namespace vime;
    using Value = plist::Value;
    auto site = management(host);
    AndroidJSON json(env, argument, plist::max_bytes);
    auto document = json.properties(json.root, text);
    auto &fields = std::get<Value::Map>(document.value);
    Registry zh{site.dictionary, false}, ja{site.dictionary, true};
    Personal store(site.path);

    if (command == 0) {
        std::erase_if(fields, [](auto &entry) { return !portable_setting(entry.first); });
        if (auto it = fields.find("vime.keyLayout"); it != fields.end()) {
            it->second.as<Value::Map>();
            it->second = Value{plist::Data{it->second.json()}};
        }
        if (store.open() != VIME_OK) throw VIME_IO_ERROR;
        zh.collect(store.words());
        ja.collect(store.words());
        auto now = std::time(nullptr);
        std::tm utc{};
        char date[32];
        if (!gmtime_r(&now, &utc) || !std::strftime(date, sizeof(date), "%Y-%m-%dT%H:%M:%SZ", &utc))
            throw VIME_INVALID_INPUT;
        Value::Map out{{"format", Value{std::string("vime-settings-backup")}}, {"version", Value{int64_t(1)}},
                       {"created", Value{std::string(date)}}, {"defaultSettings", Value{Value::Array{}}},
                       {"settings", Value{base64(plist::Writer().encode(document))}}};
        if (!zh.entries.empty()) out.emplace("chineseDictionary", Value{base64(zh.serialize())});
        if (!ja.entries.empty()) out.emplace("japaneseDictionary", Value{base64(ja.serialize())});
        auto result = Value{std::move(out)}.json();
        if (result.size() > plist::max_bytes) throw VIME_OUT_OF_RANGE;
        return result;
    }

    if ((command != 1 && command != 2) || fields.at("format").as<std::string>() != "vime-settings-backup" ||
        fields.at("version").as<int64_t>() != 1 || !archive_date(fields.at("created").as<std::string>()))
        throw VIME_INVALID_INPUT;
    auto bytes = unbase64(fields.at("settings").as<std::string>(), plist::max_bytes);
    auto decoded = plist::Reader(bytes).parse();
    auto &settings = std::get<Value::Map>(decoded.value);
    Value::Array defaults;
    if (auto it = fields.find("defaultSettings"); it != fields.end()) {
        for (auto &item : it->second.as<Value::Array>()) {
            auto &name = item.as<std::string>();
            if (portable_setting(name) && !settings.contains(name)) defaults.push_back(item);
        }
    }
    std::erase_if(settings, [](auto &entry) {
        if (!portable_setting(entry.first)) return true;
        if (entry.first == "vime.theme" && entry.second.template as<std::string>() == "custom") return true;
        // Custom keyboard definitions use an Apple-only opaque data value.
        return entry.first == "vime.customKeyboards" && std::holds_alternative<plist::Data>(entry.second.value);
    });
    if (auto it = settings.find("vime.keyLayout"); it != settings.end()) {
        auto layout = decode_document(it->second.as<plist::Data>().bytes);
        for (auto &ch : layout) if (ch == '\t' || ch == '\n' || ch == '\r') ch = ' ';
        auto string = result(env, layout.c_str());
        AndroidJSON parsed(env, string);
        it->second = parsed.properties(parsed.root, text);
    }
    // Validate the response and both dictionaries before modifying either.
    auto reply = "{\"settings\":" + decoded.json() + ",\"defaults\":" + Value{std::move(defaults)}.json() + "}";
    for (auto *dict : {&zh, &ja}) {
        auto it = fields.find(dict->japanese ? "japaneseDictionary" : "chineseDictionary");
        if (it != fields.end()) read_archive(env, *dict, unbase64(it->second.as<std::string>(), 1024 * 1024));
    }
    if (command == 2 && (!zh.entries.empty() || !ja.entries.empty())) {
        auto status = store.edit([&](PersonalWords &words) {
            if (!zh.entries.empty()) zh.apply(words, true);
            if (!ja.entries.empty()) ja.apply(words, true);
            return VIME_OK;
        });
        if (status != VIME_OK) throw status;
        reload_management(host);
    }
    return reply;
}

std::string dictionary_request(JNIEnv *env, vime_host *host, jstring argument) {
    auto site = vime::management(host);
    vime::AndroidJSON json(env, argument, 3 * 1024 * 1024);
    auto operation = text(env, json.string("op"));
    auto language = text(env, json.string("lang"));
    if (language != "zh" && language != "ja") throw VIME_INVALID_INPUT;
    vime::Registry rows{site.dictionary, language == "ja"};
    vime::Personal store(site.path);
    if (operation == "list" || operation == "export") {
        if (store.open() != VIME_OK) throw VIME_IO_ERROR;
        rows.collect(store.words());
        if (operation == "list") return rows.serialize();
        auto format = json.optional_string(json.root, "format", text).value_or("json");
        if (format != "json" && format != (rows.japanese ? "mozc" : "text")) throw VIME_INVALID_INPUT;
        vime::ExchangeFile file(cache_directory, text(env, json.string("path")), "vime_dict_export_");
        file.write(rows.serialize(format == "json"));
        return "{\"ok\":true}";
    }
    if (operation == "importScel" && !rows.japanese) {
        vime::ExchangeFile file(cache_directory, text(env, json.string("path")), "vime_scel_import_");
        auto bytes = file.read(32 * 1024 * 1024);
        auto reply = vime::import_scel(host, store, bytes);
        vime::reload_management(host);
        return reply;
    }
    if (operation == "save") read_archive(env, rows, text(env, json.string("archive")));
    else if (operation == "import") {
        vime::ExchangeFile file(cache_directory, text(env, json.string("path")), "vime_dict_import_");
        auto archive = vime::AndroidImport(env, text, result).parse(rows, file.read(4 * 1024 * 1024));
        if (archive) read_archive(env, rows, std::move(*archive));
    } else throw VIME_INVALID_INPUT;
    unsigned added = 0;
    auto status = store.edit([&](vime::PersonalWords &words) {
        added = rows.apply(words, operation == "import");
        return VIME_OK;
    });
    if (status != VIME_OK) throw status;
    vime::reload_management(host);
    return "{\"ok\":true,\"added\":" + std::to_string(added) +
        ",\"skipped\":" + std::to_string(rows.skipped + rows.entries.size() - added) + "}";
}

#if defined(VIME_MODEL) && defined(__ANDROID__)
vime::AndroidRanker ranker;
std::string model_root;
struct ModelState {
    bool installed = false;
    bool enabled = true;
    bool automatic() const { return installed && enabled; }
};
ModelState zh_model, ja_model;

bool model_installed(uint32_t lang) {
    return (lang == VIME_ZH && zh_model.installed) || (lang == VIME_JA && ja_model.installed);
}

jstring publish(JNIEnv *env, uint64_t generation, uint64_t revision, std::span<const int32_t> costs) {
    std::lock_guard lock(owner);
    if (!ranker.valid(generation)) return nullptr;
    auto frame = vime::apply_rank(current.get(), revision, costs);
    return frame ? result(env, frame) : nullptr;
}

jstring schedule(JNIEnv *env, jint budget, std::string_view input) {
    auto split = input.find(':');
    auto token = input.substr(0, split);
    auto context = split == input.npos ? std::string_view{} : input.substr(split + 1);
    uint64_t revision = 0;
    auto end = token.data() + token.size();
    auto parsed = std::from_chars(token.data(), end, revision);
    vime_status status = VIME_INVALID_ARGUMENT;
    if (budget > 0 && parsed.ec == std::errc{} && parsed.ptr == end && revision && context.size() <= 1024) {
        status = VIME_UNSUPPORTED;
        if (model_installed(vime::ranking_language(current.get())) && ranker.open(env, publish)) {
            vime::RankInput job;
            status = vime::rank_input(current.get(), revision, uint32_t(budget), job);
            if (status == VIME_OK) ranker.enqueue(std::move(job), model_root, std::string(context));
        }
    }
    return env->ExceptionCheck() ? nullptr :
        result(env, ("{\"status\":" + std::to_string(status) + "}").c_str());
}

void auto_schedule(JNIEnv *env, vime_host *host) {
    const auto lang = vime::ranking_language(host);
    if (!((lang == VIME_ZH && zh_model.automatic()) || (lang == VIME_JA && ja_model.automatic()))) return;
    // rank_input reserves this revision. Leave it free for a synchronous
    // rankBegin if this thread cannot deliver asynchronous results.
    if (!ranker.open(env, publish)) return;
    vime::RankInput job;
    if (vime::rank_input(host, 0, 500000, job) != VIME_OK) return;
    auto ctx = vime::ranking_context(host);
    if (ctx.size() > 1024) ctx = ctx.substr(ctx.size() - 1024);
    ranker.enqueue(std::move(job), model_root, std::string(ctx));
}
#endif

jstring request(JNIEnv *env, const char *command, jint value = 0, jint extra = 0,
                jstring argument = nullptr, jstring name = nullptr) {
    try {
        auto key = name ? text(env, name) : std::string(command);
        std::lock_guard lock(owner);
        auto *host = current.get();
#if defined(VIME_MODEL) && defined(__ANDROID__)
        if (key == "rankAsync") return schedule(env, value, text(env, argument));
        if (key == "startInput" || key == "privateInput" || key == "setMode" || key == "hostChanged" ||
            key == "observeDocument" || key == "setLeftContext" ||
            key == "setPreferences" || key == "clearComposition" ||
            key == "handleMemoryPressure" || key == "releaseInactiveResources")
            ranker.invalidate(key == "handleMemoryPressure" || key == "releaseInactiveResources");
#endif
        if (key == "settingsArchive") {
            auto archive = settings_archive(env, host, value, argument);
            return result(env, archive.c_str());
        }
        if (key == "dictionary") {
            try { return result(env, dictionary_request(env, host, argument).c_str()); }
            catch (...) { return env->ExceptionCheck() ? nullptr : env->NewStringUTF("{\"error\":\"dictionary\"}"); }
        }
        if (key == "learned") {
            try {
                vime::AndroidJSON json(env, argument, 6 * 1024 * 1024);
                vime::LearnedRequest req;
                req.operation = text(env, json.string("op"));
                req.language = text(env, json.string("lang"));
                if (req.operation == "forget") {
                    req.text = text(env, json.string("text"));
                    req.reading = text(env, json.string("reading"));
                }
                if (req.operation == "import") req.data = text(env, json.string("data"));
#if defined(VIME_MODEL) && defined(__ANDROID__)
                return result(env, vime::learned_words(host, req, ranker.ja_ready(), ranker.zh_ready()).c_str());
#else
                return result(env, vime::learned_words(host, req).c_str());
#endif
            } catch (...) {
                return env->ExceptionCheck() ? nullptr : env->NewStringUTF("{\"error\":\"learningStore\"}");
            }
        }
        if (key == "startInput") {
            auto allow = pending_learning;
            pending_learning = false;
            auto frame = vime_host_send(host, "startInput", 0, 0, "", 0);
            if (allow && frame) frame = vime_host_send(host, "privateInput", 0, 0, "", 0);
#if defined(VIME_MODEL) && defined(__ANDROID__)
            if (allow) ranker.preload(env, publish, model_root, zh_model.automatic(), ja_model.automatic());
#endif
            return result(env, frame);
        }
        if (key != "setPreferences" && key != "keyInfo" && key != "setMode" && key != "state" &&
            key != "hanReading" && key != "kanaReading")
            pending_learning = false;
        if (key == "privateInput") pending_learning = value == 0;
        if (key == "resolveLetterTap" || key == "letterTapDone")
            return result(env, vime::AndroidJSON(env, argument).tap(host, text, key == "letterTapDone").c_str());
        if (key == "catalogs") return result(env, vime::catalogs(host).c_str());
        if (key == "keyInfo") return result(env, vime::AndroidJSON(env, argument).keys(host, text).c_str());
        if (key == "setPreferences") {
            vime::AndroidJSON json(env, argument);
            const int bits = json.preferences(text);
            auto strings = json.optional_object("string");
            auto scheme = json.optional_string(strings, "vime.shuangpinScheme", text);
            auto date_fmt = json.optional_string(strings, "vime.chineseDateFormat", text).value_or("chinese");
            auto time_fmt = json.optional_string(strings, "vime.chineseTimeFormat", text).value_or("colon");
            auto offset = json.optional_int(json.root, "offsetSeconds");
            vime::set_special_options(host, std::move(date_fmt), std::move(time_fmt),
                                      offset.has_value(), offset.value_or(0));
#if defined(VIME_MODEL) && defined(__ANDROID__)
            auto [want_zh, want_ja] = json.model_preferences(text);
            zh_model.enabled = want_zh;
            ja_model.enabled = want_ja;
            ranker.preload(env, publish, model_root, zh_model.automatic(), ja_model.automatic());
#endif
            return result(env, vime_host_send(host, "configure", bits, 0, scheme ? scheme->c_str() : "", 0));
        }
        if (key == "glide") return result(env, vime::AndroidJSON(env, argument).glide(host).c_str());
        if (key == "selectionReading") {
            vime::AndroidJSON json(env, argument);
            auto selected = text(env, json.string("text"));
            // Android 10+ reads the selection with ICU too; the host falls
            // back to that simplified text and pinyin.
            auto simplified = json.optional_string(json.root, "simplified", text).value_or("");
            auto pinyin = json.optional_string(json.root, "pinyin", text).value_or("");
            if (!simplified.empty() || !pinyin.empty())
                vime_host_send(host, "selectionFallback", 0, 0, (simplified + "\t" + pinyin).c_str(), 0);
            auto frame = vime_host_send(host, "selectionReading", value, 0, selected.c_str(), 0);
            // The caller only replaces a selection when the response is not {}.
            if (!frame || !std::string_view(frame).starts_with("{\"status\":0,")) return env->NewStringUTF("{}");
            return result(env, frame);
        }
        if (key == "observeDocument") {
            try {
                vime::AndroidJSON json(env, argument);
                auto before = text(env, json.string("before"));
                vime::observe_document(host, json.optional_string(json.root, "doc", text).value_or(""), before,
                                       json.optional_string(json.root, "after", text).value_or(""),
                                       json.boolean(json.root, "ownDeletion", false));
                return result(env, vime_host_send(host, "setLeftContext", 0, 0, before.c_str(), 0));
            } catch (...) {
                vime::observe_document(host, {}, {}, {});
                throw;
            }
        }
        if (key == "deleteStepsBegin")
            vime::document_clusters(host, graphemes(env, vime::document_before(host)));
        auto input = text(env, argument);
        if (key == "calculation") return result(env, ("{" + vime::calculation::fields(input) + "}").c_str());
        if (key == "hanReading" || key == "kanaReading")
            return result(env, vime::lookup_reading(host, key == "kanaReading", input).c_str());
        if (key == "contraction") return result(env, vime::contraction(input).c_str());
        auto frame = vime_host_send(host, key.c_str(), value, extra, input.c_str(), 0);
#if defined(VIME_MODEL) && defined(__ANDROID__)
        if (frame && (key == "type" || key == "backspace" || key == "kana" || key == "kanaModifier" ||
            key == "kanaUndo" || key == "select" || key == "selectExpanded" || key == "chooseSyllable" ||
            key == "setRange" || key == "adjustRange"))
            auto_schedule(env, host);
#endif
        return result(env, frame);
    } catch (...) { return env->ExceptionCheck() ? nullptr : env->NewStringUTF("{}"); }
}
}

#define ENGINE(name) Java_com_voltline_vime_engine_NativeEngine_##name
extern "C" {
JNIEXPORT jboolean JNICALL ENGINE(start)(JNIEnv *env, jclass, jstring data, jstring resources, jstring cache) {
    try {
        auto directory = text(env, resources);
        if (directory.empty()) return JNI_FALSE;
        auto root = text(env, data);
        auto store = root.empty() ? std::string{} : root + "/native.vusr";
        auto cache_path = text(env, cache);
        for (const auto *path : {&root, &cache_path}) {
            if (path->empty()) continue;
            if (mkdir(path->c_str(), 0700) && errno != EEXIST) return JNI_FALSE;
            struct stat info{};
            if (lstat(path->c_str(), &info) || !S_ISDIR(info.st_mode)) return JNI_FALSE;
        }
        Host host(vime_host_open_with_store((directory + "/native.vdict").c_str(), cache_path.c_str(),
                                             store.empty() ? nullptr : store.c_str()), vime_host_close);
        if (!host) return JNI_FALSE;
        std::lock_guard lock(owner);
        pending_learning = false;
        cache_directory.swap(cache_path);
#if defined(VIME_MODEL) && defined(__ANDROID__)
        ranker.invalidate(true);
        model_root = directory;
        zh_model = {vime::HostScorer::installed(directory, VIME_ZH)};
        ja_model = {vime::HostScorer::installed(directory, VIME_JA)};
#endif
        current.swap(host);
        return JNI_TRUE;
    } catch (...) { return JNI_FALSE; }
}
JNIEXPORT jstring JNICALL ENGINE(call)(JNIEnv *env, jclass, jstring key, jint value, jstring input) {
    return request(env, "", value, 0, input, key);
}
JNIEXPORT void JNICALL ENGINE(setLeftContext)(JNIEnv *env, jclass, jstring left) {
    request(env, "setLeftContext", 0, 0, left);
}
#define SIMPLE(name) JNIEXPORT jstring JNICALL ENGINE(name)(JNIEnv *env, jclass) { return request(env, #name); }
#define TEXT(name) JNIEXPORT jstring JNICALL ENGINE(name)(JNIEnv *env, jclass, jstring input) { return request(env, #name, 0, 0, input); }
#define NUMBER(name) JNIEXPORT jstring JNICALL ENGINE(name)(JNIEnv *env, jclass, jint i) { return request(env, #name, i); }
#define PAIR(name) JNIEXPORT jstring JNICALL ENGINE(name)(JNIEnv *env, jclass, jint i, jint j) { return request(env, #name, i, j); }
SIMPLE(startInput)
SIMPLE(backspace)
SIMPLE(space)
SIMPLE(enter)
SIMPLE(confirm)
SIMPLE(kanaModifier)
TEXT(hostChanged)
TEXT(type)
TEXT(insertLiteral)
TEXT(chooseSyllable)
NUMBER(select)
NUMBER(kanaPunctuation)
PAIR(setMode)
PAIR(kana)
}
