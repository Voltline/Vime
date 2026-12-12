#if defined(__ANDROID__)
#pragma once
#ifdef __cplusplus
extern "C" {
#endif
// The caller frees the returned words:score:syllables string using vime_rime_string_free.
char *vime_phrase_reading(const char *path, const char *text, const char *choices);
#ifdef __cplusplus
}
#endif
#endif
