#pragma once
#include <vime/vime.h>
#include <functional>
#include <string>
#include "english.hpp"

namespace vime {
struct JapaneseCorrectionMeta;
std::string normalize_pinyin(const vime_dictionary *dictionary, std::string_view input);
struct DeleteHistory;
std::shared_ptr<DeleteHistory> begin_steps(vime_session *session);
size_t deleted_count(const DeleteHistory &history);
std::string delete_keys(vime_session *session, DeleteHistory &history, int count);
bool plausible_key(const vime_session *session, std::string_view held, char32_t key);
bool has_scheme(const vime_dictionary *dictionary, std::string_view scheme);
std::vector<std::pair<char, std::string>> shuangpin_hints(const vime_dictionary *dictionary, std::string_view scheme);
// Presentation helpers shared by the Swift and JNI adapters.
std::pair<std::string, std::string> selection_reading(const vime_session *session, std::string_view text);
bool pending_learning(const vime_session *session);
vime_status forget_word(vime_session *session, uint64_t revision, uint32_t index);
WordHints word_hints(const vime_session *session, std::string_view word);
// A column pick rewrites a complete pinyin reading in one transaction.
vime_status replace_pinyin(vime_session *session, std::string_view keys, std::string_view first);
uint64_t new_candidate_revision();
uint64_t candidate_revision(const vime_session *session);
uint64_t refresh_candidates(vime_session *session);
std::string chinese_literal(const vime_session *session);
// The words already chosen ahead of the open input (我 in 我ni hao), and the
// number of keys still open after them.
std::string chinese_chosen(const vime_session *session);
size_t chinese_open_keys(const vime_session *session);
std::string convert_script(const vime_dictionary *dictionary, std::string_view text, uint32_t script);
vime_status adjust_range(vime_session *session, int delta);
std::string kana_range(const vime_session *session);
std::string kana_suffix(const vime_session *session, uint32_t consumed);
std::string japanese_raw_keys(const vime_session *session);
std::string japanese_all_raw_keys(const vime_session *session);
std::string japanese_finalized_kana(const vime_session *session);
uint32_t japanese_input_keys(const vime_session *session);
uint32_t japanese_active_keys(const vime_session *session);
vime_status update_live_options(vime_session *session, uint32_t flags);
bool japanese_pending_n(const vime_session *session);
std::string japanese_settled_live_prefix(const vime_session *session);
std::string session_raw_keys(const vime_session *session);
vime_status backspace_nine_key_tail(vime_session *session);
std::vector<std::string> exact_emoji(const vime_dictionary *dictionary, std::string_view key, size_t limit);
using PersonalFilter = std::function<bool(std::string_view text, uint32_t flags, bool prefix_match)>;
void set_personal_filter(vime_session *session, PersonalFilter filter);
const JapaneseCorrectionMeta *japanese_correction_meta(const vime_session *session, std::string_view reading);
std::string chinese_open_raw(const vime_session *session);
bool mixed_initials_lead(const vime_session *session);
bool chinese_candidate_detail(const vime_session *session, uint32_t index, std::string &genuine, bool &is_sentence);
std::string chinese_character_readings(const vime_dictionary *dictionary);
}
