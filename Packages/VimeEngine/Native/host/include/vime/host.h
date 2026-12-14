#ifndef VIME_HOST_H
#define VIME_HOST_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

/* One serial owner per host. Strings are NUL-terminated UTF-8. The result
   belongs to the host until the next request. An error snapshot has no edits.
   Each field begins with startInput. Use a displayed revision for select.
   Revision zero is reserved for synchronous legacy index-only selection. */
typedef struct vime_host vime_host;
vime_host *vime_host_open(const char *dictionary_path);
vime_host *vime_host_open_cached(const char *dictionary_path, const char *private_cache_directory);
/* The optional personal store is opened only after privateInput(0) for the
   current field. NULL selects in-memory learning. startInput detaches it.
   After applying an edit with learningRevision, send acknowledge with that
   revision and a unique nonzero decimal UInt64 event identifier as text. */
vime_host *vime_host_open_with_store(const char *dictionary_path, const char *private_cache_directory,
                                     const char *personal_store_path);
void vime_host_close(vime_host *host);

/* "configure" accepts these bits as value. It replaces the previous
   preferences. Phonetic changes take effect on the next composition.
   Traditional defaults apply to Bopomofo, Cangjie, Quick and Jyutping.
   "shuangpinScheme" takes the name in text (see vime_set_shuangpin).
   The key map changes immediately, the decoder after the current input. */
enum {
    VIME_PREF_LIVE = 1, VIME_PREF_WIDE_SPACE = 2, VIME_PREF_TRADITIONAL = 4,
    VIME_PREF_TRADITIONAL_LAYOUTS = 8, VIME_PREF_TAIWAN = 16,
    VIME_PREF_RETROFLEX = 32, VIME_PREF_NASAL = 64, VIME_PREF_INITIALS = 128,
    VIME_PREF_SPELLING = 256, VIME_PREF_PINYIN_KANJI = 512, VIME_PREF_KATAKANA = 1024,
    VIME_PREF_ASCII_CHINESE = 2048, VIME_PREF_ASCII_JAPANESE = 4096,
    VIME_PREF_JA_COMMA = 8192, VIME_PREF_JA_PERIOD = 16384,
    VIME_PREF_REGION_CN = 32768, VIME_PREF_KOREAN_ONLY = 65536,
    VIME_PREF_UNDO_CONVERSION = 131072, VIME_PREF_SUGGESTIONS = 262144,
    VIME_PREF_NO_JA_NUMBERS = 524288, VIME_PREF_NO_RADICAL = 1048576
};
const char *vime_host_send(vime_host *host, const char *command, int32_t value,
                           int32_t extra, const char *text, uint64_t revision);

#ifdef __cplusplus
}
#endif
#endif
