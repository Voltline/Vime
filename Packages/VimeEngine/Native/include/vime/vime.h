#ifndef VIME_ENGINE_H
#define VIME_ENGINE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define VIME_ABI_VERSION 1
enum {
    VIME_ZH = 1, VIME_JA = 2, VIME_NINE_KEY = 3, VIME_SHUANGPIN = 4,
    VIME_BOPOMOFO = 5, VIME_CANGJIE = 6, VIME_QUICK = 7, VIME_WUBI = 8, VIME_JYUTPING = 9,
    VIME_ROMAJI = 17, VIME_KOREAN = 21, VIME_CHEONJIIN = 22, VIME_ENGLISH = 24
};
typedef int32_t vime_status;
enum {
    VIME_OK = 0, VIME_INVALID_ARGUMENT = 1, VIME_BAD_DICTIONARY = 2,
    VIME_INVALID_INPUT = 3, VIME_OUT_OF_RANGE = 4, VIME_STALE = 5,
    VIME_NO_MEMORY = 6, VIME_UNSUPPORTED = 7, VIME_IO_ERROR = 8, VIME_CORRUPT_STORE = 9
};

typedef struct vime_dictionary vime_dictionary;
typedef struct vime_session vime_session;

/* Strings are borrowed NUL-terminated UTF-8, valid until the next successful
   mutation of this session or its destruction. Counts are raw input Unicode scalars, including romaji.
   Each session has one serial owner. Independent sessions may share a dictionary. */
typedef struct {
    const char *text;
    const char *reading;
    uint32_t consumed;
    uint32_t cost;
    uint64_t revision;
    uint32_t index;
} vime_candidate;

uint32_t vime_abi_version(void);
/* The input bytes can be released after open. Sessions retain the dictionary. */
vime_status vime_dictionary_open(const uint8_t *bytes, size_t size, vime_dictionary **out);
/* Map a read-only pack. Replace files by rename; never modify a mapped file in place. */
vime_status vime_dictionary_map(const char *path, vime_dictionary **out);
/* Optional fast reopen for immutable, locally installed packs. Pass an
   application-private cache directory. First open and file identity changes
   run full validation. Use vime_dictionary_map for untrusted input or when
   the storage does not maintain stable inode and nanosecond change times. */
vime_status vime_dictionary_map_cached(const char *path, const char *cache_directory,
                                       vime_dictionary **out);
/* Callbacks borrow strings for the duration of a call. Lookup returns the most
   frequent readings for an exact surface or suffixes following a surface prefix. */
typedef void (*vime_word_callback)(void *context, const char *text, const char *reading, uint32_t cost);
vime_status vime_lookup(const vime_dictionary *dictionary, uint32_t language, const char *surface,
                        int32_t continuations, uint32_t limit, vime_word_callback callback, void *context);
void vime_dictionary_close(vime_dictionary *dictionary);
vime_status vime_session_create(const vime_dictionary *dictionary, uint32_t language,
                                vime_session **out);
void vime_session_destroy(vime_session *session);

enum { VIME_SPELLING = 1, VIME_MIXED_ENGLISH = 2, VIME_INITIALS = 4, VIME_FUZZY = 8,
       VIME_PINYIN_KANJI = 16, VIME_LITERAL = 32, VIME_CALENDAR = 64,
       VIME_COMPLETION = 128, VIME_PARTICLE = 256, VIME_GLIDE = 512, VIME_DISPLAY_READING = 1024,
       VIME_LEARNED = 2048, VIME_REGISTERED = 4096, VIME_SHORTCUT = 8192, VIME_HOLD_PREFIX = 16384,
       VIME_FUZZY_RETROFLEX = 32768, VIME_FUZZY_NASAL = 65536, VIME_FUZZY_INITIALS = 131072,
       VIME_KOREAN_ONLY = 262144 };

/* All access to a store and its attached sessions is serial. A NULL path
   creates an in-memory store. NULL attachment (the default) is private:
   no personal candidates, no acknowledgement or learning file access. */
typedef struct vime_store vime_store;
typedef struct {
    uint64_t event_id;
    uint32_t language;
    uint32_t kind; /* VIME_LEARNED, VIME_REGISTERED or VIME_SHORTCUT */
    const char *keys;
    const char *reading;
    const char *text;
    int32_t count; /* positive delta, negative forget */
} vime_user_event;
vime_status vime_store_open(const char *path, vime_store **out);
void vime_store_close(vime_store *store);
/* Atomic, ordered import. Event IDs are stable across retries and must be
   unique within this store. On success applied excludes duplicate IDs. */
vime_status vime_store_apply(vime_store *store, const vime_user_event *events,
                             uint32_t count, uint32_t *applied);
vime_status vime_store_clear_learning(vime_store *store, uint64_t event_id);
vime_status vime_session_set_store(vime_session *session, const vime_store *store);
/* Acknowledge only a successful insertion in the same field and revision.
   A held Chinese prefix has no event. Only the final combined insertion
   can learn the whole phrase, provided its segments share a store and
   contain no registration or shortcut. Restore retracts this increment. */
vime_status vime_acknowledge(vime_session *session, uint64_t selected_revision, uint64_t event_id);
/* English is direct input. Consume the edit once after each successful type,
   backspace, select or restore and before the next command. Replace only the exact
   prefix immediately before the current insertion point. For a selection
   this edit includes the text returned by vime_select: apply it once only. */
typedef struct {
    const char *replace_before;
    const char *insert;
    uint64_t revision;
} vime_edit;
vime_status vime_take_edit(vime_session *session, vime_edit *out);
/* English word before the insertion point as tracked by this session.
   Compare it to the field suffix before accepting a completion. */
const char *vime_direct_prefix(const vime_session *session);
/* Coordinates in key widths, origin at the Q key centre. Pass 26 centres
   ordered a..z, or NULL for staggered QWERTY. Touch types the best key.
   Glide produces a candidate list for explicit selection, with no edit. */
typedef struct { float x, y; } vime_point;
int32_t vime_glide_needs_space(const char *context_before);
vime_status vime_glide(vime_session *session, const vime_point *path, size_t count,
                       const vime_point *centres);
vime_status vime_touch(vime_session *session, vime_point point, const vime_point *centres);

/* Search results borrow text until the callback returns. Hosts apply emoji tone
   preference and platform availability after ranking. */
vime_status vime_emoji_search(const vime_dictionary *dictionary, const char *query, uint32_t limit,
                              vime_word_callback callback, void *context);
vime_status vime_japanese_next(const vime_dictionary *dictionary, const char *preceding, uint32_t limit,
                               vime_word_callback callback, void *context);
/* Longer words that begin with the end of `preceding` (the last committed
   conversion): each result is the whole word, with `reading` set to the
   committed tail it replaces. Costs include the grammar connection from the
   word before that tail, as in vime_japanese_next. */
vime_status vime_japanese_extend(const vime_dictionary *dictionary, const char *preceding, uint32_t limit,
                                 vime_word_callback callback, void *context);
/* Calendar candidates use a host-provided local date (YYYYMMDD), zero disables. */
vime_status vime_set_date(vime_session *session, uint32_t date);
/* A read-only preview. No insertion is performed. */
const char *vime_live_preedit(const vime_session *session);
/* Configure an empty session. Nine-key, Shuangpin and Jyutping use raw keys
   by default. VIME_DISPLAY_READING enables spaced readings. In Jyutping
   only explicitly typed tones appear as digits.
   VIME_KOREAN_ONLY suppresses Latin suggestions in two-set Korean.
   VIME_HOLD_PREFIX keeps a partial Chinese selection in the preedit even
   at the end. Without it, end selections commit the prefix immediately.
   VIME_FUZZY enables all three groups. The individual flags enable only
   the specified groups. Matching candidates still report VIME_FUZZY.
   Corrections retain the original input length. */
vime_status vime_set_options(vime_session *session, uint32_t flags);

/* Select flypy, ziranma, mspy, sogou, abc or pyjj on an idle Shuangpin
   session. An empty name restores the dictionary's build-time scheme.
   Runtime switching needs a pack with both zh and shuangpin. Missing tables
   return VIME_UNSUPPORTED and leave the current scheme intact. */
vime_status vime_set_shuangpin(vime_session *session, const char *scheme);
uint32_t vime_candidate_flags(const vime_session *session, uint64_t revision, uint32_t index);
enum { VIME_ORIGINAL, VIME_SIMPLIFIED, VIME_TRADITIONAL, VIME_TAIWAN, VIME_HONG_KONG };
/* A script change invalidates the old candidate revision. */
vime_status vime_set_script(vime_session *session, uint32_t script);
/* Reopen selected text in an empty session using the reverse reading index. */
vime_status vime_reconvert(vime_session *session, const char *surface);
/* Call only when the host can replace the exact last insertion in this field.
   Restores the original input and selection range. Rejects stale receipts. */
vime_status vime_restore(vime_session *session, uint64_t selected_revision, const char *inserted);
void vime_reset(vime_session *session);
const char *vime_preedit(const vime_session *session);
/* Full pinyin only: UTF-16 offsets in vime_preedit() where the best reading
   starts another syllable, for a renderer that spaces the letters apart
   (ni|hao, ni|h). Explicit separators are left alone. Writes at most
   capacity offsets, ascending, and returns how many there are. */
uint32_t vime_syllable_breaks(const vime_session *session, uint32_t *offsets, uint32_t capacity);
/* Chinese raw input including keys behind a held selection. NULL otherwise. */
const char *vime_chinese_keys(const vime_session *session);
/* Offsets are UTF-16 code units from the start of vime_preedit(), including
   any fixed, selected text. Before the first set, the caret is at the end.
   The setter returns VIME_OK even for an out-of-bounds offset. Read back the
   actual nearest legal position with vime_caret(). The fixed prefix is never
   editable. Full pinyin and nine-key allow letter boundaries. Other Chinese
   layouts snap to syllable/code boundaries (earlier on ties). While inside,
   candidates cover only the left input, with whole-input suggestions paused.
   Every selection returns the caret to the end. Non-Chinese layouts return
   VIME_UNSUPPORTED. Always read preedit and caret together after a change.
   Moving the caret never changes the bytes of vime_preedit(). The offset
   is separate and defaults to the UTF-16 length of the displayed text. */
vime_status vime_set_caret(vime_session *session, uint32_t offset);
uint32_t vime_caret(const vime_session *session);
/* Insert a nonempty UTF-8 span atomically at the caret. Backspace removes
   one input key before it, after undoing a lock at that position.
   Jyutping accepts optional tone digits 1..6 or v/x/q/vv/xx/qq after a
   syllable. A doubled tone letter consumes two input keys. */
vime_status vime_type(vime_session *session, const char *keys, size_t length);
/* Cheonjiin taps carry elapsed time since the last tap. At 1000 ms the
   consonant starts a new cycle. vime_type uses 100 ms for scripted input. */
vime_status vime_tap(vime_session *session, const char *key, uint32_t elapsed_ms);
vime_status vime_backspace(vime_session *session);
/* Restrict to an exact prefix in raw keys. With an active caret the shorter
   of this count and the keys before the caret wins. Zero removes the explicit
   range. Typing clears the range. The fixed prefix is excluded from counts. */
vime_status vime_set_range(vime_session *session, uint32_t count);
/* Next unlocked pinyin choices for the current input. A lock does not commit text.
   Backspace at the same position undoes the lock before removing any keys. */
vime_status vime_syllables(const vime_session *session, vime_word_callback callback, void *context);
vime_status vime_lock_syllable(vime_session *session, const char *reading);
/* vime_lock_syllable replaces the first constraint. The following operation
   adds a constraint after it. The getter joins locked readings with spaces. */
vime_status vime_lock_next(vime_session *session, const char *reading);
const char *vime_locked_syllable(const vime_session *session);
/* Optional ranking. Copy the first count candidates on the serial owner,
   then score the copies off-session. Only one same-span batch per revision.
   A frozen, stale or late result cannot change the list. The deadline covers
   copying and scoring. A session never waits for a scorer. */
typedef struct {
    uint64_t revision;
    uint32_t count;
    uint32_t consumed;
} vime_rank_batch;
vime_status vime_rank_begin(vime_session *session, uint32_t limit, uint32_t budget_us,
                            vime_rank_batch *batch);
/* Signed cost adjustments in original order. Lower wins, ties retain order.
   On success read the new revision before selecting. */
vime_status vime_rank_finish(vime_session *session, uint64_t revision,
                             const int32_t *adjustments, uint32_t count);
void vime_rank_freeze(vime_session *session);
/* Drop optional score work and unused buffers, preserving visible candidates,
   input, selection receipts, direct edits, store and dictionary. */
void vime_trim(vime_session *session);
uint32_t vime_candidate_count(const vime_session *session);
vime_status vime_candidate_at(const vime_session *session, uint32_t index, vime_candidate *out);
/* Submit the revision and index together. On success insert *commit once and
   replace the marked text with vime_preedit(). For a middle selection with
   keys remaining, *commit is empty. The selected text stays fixed in the
   preedit until the last selection commits it together with the suffix.
   On failure *commit is NULL. */
vime_status vime_select(vime_session *session, uint64_t revision, uint32_t index,
                        const char **commit);

#ifdef __cplusplus
}
#endif
#endif
