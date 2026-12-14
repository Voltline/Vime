// A small C interface over librime for Swift. Every call catches C++
// exceptions, and every string a snapshot returns is a copy the caller frees
// with vime_rime_snapshot_free.
#ifndef VIME_RIME_H
#define VIME_RIME_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#if defined(__ANDROID__)
#include "VimeReading.h"
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef uintptr_t VimeRimeSession;

typedef struct {
    char *text;
    char *comment;
    /// Completes the input past what was typed, such as a longer phrase.
    bool completion;
    /// The candidate before display filters such as the simplifier, so
    /// simplified text while traditional characters are shown. NULL when it
    /// equals `text`.
    char *genuine;
    /// Converts the input up to its end, not only a leading part of it.
    bool coversInput;
    /// Learned from what the user typed before.
    bool userPhrase;
    /// Made up of several dictionary words rather than being one entry.
    bool sentence;
    /// Rime's ranking score; higher is likelier.
    double quality;
} VimeRimeCandidate;

typedef struct {
    /// Raw input, such as pinyin; NULL when nothing is composed.
    char *input;
    /// The composition as shown, with UTF-8 byte offsets into it.
    char *preedit;
    int32_t cursor;
    int32_t selectionStart;
    int32_t selectionEnd;
    /// Text the host should insert, taken from the engine once.
    char *commit;
    /// The first candidates of the whole list, not only the current page.
    VimeRimeCandidate *candidates;
    int32_t candidateCount;
    int32_t highlighted;
    int32_t pageSize;
    /// The last dictionary word of `commit`, before display filters, and its
    /// syllable code for vime_rime_continuations. NULL when the commit did
    /// not end with a dictionary word, such as raw input; the code alone is
    /// NULL for a table word that carries none.
    char *commitWord;
    char *commitCode;
    /// The caret as an offset into `input`; its length when at the end.
    int32_t inputCaret;
} VimeRimeSnapshot;

typedef struct {
    /// The rest of the phrase after the word asked about, as shown.
    char *text;
    /// The same before display filters (simplified characters).
    char *genuine;
    /// The syllable code of `genuine`, for asking about it in turn.
    char *code;
} VimeRimeContinuation;

typedef struct {
    VimeRimeContinuation *items;
    int32_t count;
} VimeRimeContinuations;

/// Starts the engine once per process. `shared` holds the prebuilt data, and
/// `user` is a writable directory for user dictionaries.
bool vime_rime_start(const char *shared, const char *user);
void vime_rime_stop(void);

/// Compiles the schemas listed in `shared`/default.yaml into `staging`.
/// Meant for the build machine, not for the keyboard.
bool vime_rime_build(const char *shared, const char *user, const char *staging);

/// Compiles an OpenCC text dictionary into the binary form (.ocd2) that
/// the conversion configs in the shared data's opencc folder load.
/// Meant for the build machine, not for the keyboard.
bool vime_opencc_build_dictionary(const char *text, const char *binary);

/// Called on the engine's thread before a commit is learned; returning false
/// keeps the user dictionary unchanged. The text is the whole commit.
typedef bool (*VimeRimeLearningFilter)(const char *text);
void vime_rime_set_learning_filter(VimeRimeLearningFilter filter);

VimeRimeSession vime_rime_create_session(void);
void vime_rime_destroy_session(VimeRimeSession session);
/// Ends every session. Their learning is written first, and the user
/// dictionaries close once nothing uses them, releasing their file locks.
void vime_rime_destroy_all_sessions(void);
bool vime_rime_select_schema(VimeRimeSession session, const char *schema);
/// X11 keysym and Rime modifier mask. False when the engine did not use it.
bool vime_rime_process_key(VimeRimeSession session, int32_t keycode, int32_t mask);
/// Index into the whole candidate list.
bool vime_rime_select_candidate(VimeRimeSession session, size_t index);
bool vime_rime_set_input(VimeRimeSession session, const char *input);
void vime_rime_clear(VimeRimeSession session);
/// Moves the caret to `position` in the raw input (clamped to its length):
/// later keys and BackSpace act there, and the candidates cover the input
/// before it. Selecting the candidate that reaches it sends it to the end.
void vime_rime_set_caret(VimeRimeSession session, size_t position);
/// Commits the whole composition with its current selections.
bool vime_rime_commit_composition(VimeRimeSession session);
bool vime_rime_is_composing(VimeRimeSession session);
/// Commits the highlighted candidate when the input is exactly `length`
/// letters of `alphabet` and the candidate is a table word, not a sentence:
/// a shape code that tops out at that many codes (五笔's four) commits it
/// as the next code key comes. True when it committed.
bool vime_rime_commit_full_code(VimeRimeSession session, int32_t length, const char *alphabet);
/// Turns a schema option on or off, such as the simplifier's.
void vime_rime_set_option(VimeRimeSession session, const char *option, bool value);

VimeRimeSnapshot vime_rime_snapshot(VimeRimeSession session, int32_t candidateLimit);
void vime_rime_snapshot_free(VimeRimeSnapshot *snapshot);

/// Phrases of the session's dictionary that begin with `word` read as `code`
/// (from a snapshot or an earlier continuation), likeliest first, at most
/// `limit`. A non-NULL `opencc_config` (e.g. "s2t.json") converts their
/// text as the simplifier with that config would.
VimeRimeContinuations vime_rime_continuations(VimeRimeSession session, const char *word, const char *code,
                                              int32_t limit, const char *opencc_config);
/// Phrases continuing `word` (simplified characters) in `session`'s
/// dictionary, spelled from the readings of its characters, for a word typed
/// without pinyin, such as by 仓颉 or 速成. As vime_rime_continuations.
VimeRimeContinuations vime_rime_text_continuations(VimeRimeSession session, const char *word,
                                                   int32_t limit, const char *opencc_config);
void vime_rime_continuations_free(VimeRimeContinuations *continuations);

/// Every single-character entry of a compiled table (`*.table.bin`) as
/// "character<TAB>syllable<TAB>weight" lines, one per reading (the weight is
/// the table's, the log of the dictionary's); NULL when the table cannot
/// be read. Needs no running engine. Free with vime_rime_string_free.
char *vime_rime_character_readings(const char *table);
/// Points OpenCC at `shared`'s `opencc/` folder when nothing has yet (the
/// engine's start sets it too), so conversion needs no running engine.
void vime_rime_opencc_set_shared_data(const char *shared);
/// Converts `text` with the OpenCC config (e.g. "s2t.json", "s2tw.json") under
/// the shared data's `opencc/` directory. Returns NULL when no shared data
/// is set, `config` is invalid, or conversion fails. Free with
/// vime_rime_string_free.
char *vime_rime_opencc_convert(const char *config, const char *text);
/// The `<name_space>/opencc_config` of `session`'s active schema (e.g.
/// "s2t.json" or "s2twp.json"; NULL `name_space` reads "simplifier"), or NULL
/// when unavailable. Free with vime_rime_string_free.
char *vime_rime_schema_opencc_config(VimeRimeSession session, const char *name_space);
void vime_rime_string_free(char *text);

/// Writes the entries of the user dictionary database at `database` (a
/// `.userdb` folder named `name`) as Rime's text export, one
/// "phrase<TAB>code<TAB>commits" line each; the number written, or -1. The
/// database must not be open elsewhere: read a copy of one in use.
int32_t vime_rime_userdb_export(const char *database, const char *name, const char *text);
/// Merges such a text file into the database, creating it if needed: a
/// positive count adds a phrase or raises it, a negative one deletes it. The
/// number of lines read, or -1. The engine must be stopped, or using another
/// directory.
int32_t vime_rime_userdb_import(const char *database, const char *name, const char *text);

#ifdef __cplusplus
}
#endif

#endif
