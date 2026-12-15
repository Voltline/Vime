#pragma once
#include <vime/host.h>
#include "dictionary.hpp"
#include <map>
#include "calibration.hpp"

namespace vime {
void observe_document(vime_host *host, std::string id, std::string before, std::string after,
                      bool own_deletion = false);
std::string_view document_before(const vime_host *host);
std::string_view ranking_context(const vime_host *host);
uint32_t ranking_language(const vime_host *host);
void set_special_options(vime_host *host, std::string date_format, std::string time_format,
                         bool has_offset, int offset_seconds);
void document_clusters(vime_host *host, std::vector<std::string> clusters);
struct Management {
    const vime_dictionary *dictionary;
    std::string path;
};
Management management(vime_host *host);
void reload_management(vime_host *host);
class Personal;
struct LearnedRequest;
std::string learned_words(vime_host *host, const LearnedRequest &request,
                          bool ja_ready = false, bool zh_ready = false);
std::string import_scel(vime_host *host, Personal &store, std::string_view bytes);
using SwipeMap = std::map<char, std::string>;
std::string resolve_tap(vime_host *host, double x, double y, unsigned bucket, char32_t touched,
                        std::span<const KeyBody> keys, bool prior, std::string_view held, int interval);
void record_tap(vime_host *host, Touch tap);
std::string catalogs(const vime_host *host);
std::string key_info(vime_host *host, const SwipeMap &custom, bool address);

// Android asks for readings as plain text, not a state frame.
std::string lookup_reading(const vime_host *host, bool japanese, std::string_view text);
std::string glide_words(const vime_host *host, std::span<const vime_point> trace, const vime_point *keys);
}
