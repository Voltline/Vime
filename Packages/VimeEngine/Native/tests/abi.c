#include "vime/vime.h"
#include <string.h>

/* Compiled as C so C++ name mangling and non-C declarations break this test. */
int c_api_smoke(vime_dictionary *dictionary) {
    vime_session *session = NULL;
    if (vime_abi_version() != VIME_ABI_VERSION ||
        vime_session_create(dictionary, VIME_ZH, &session) != VIME_OK) return 0;
    vime_candidate candidate;
    const char *commit = NULL;
    int ok = vime_type(session, "ni", 2) == VIME_OK &&
             vime_caret(session) == 2 &&
             vime_set_caret(session, 1) == VIME_OK && vime_caret(session) == 1 &&
             vime_set_caret(session, UINT32_MAX) == VIME_OK && vime_caret(session) == 2 &&
             vime_candidate_at(session, 0, &candidate) == VIME_OK &&
             vime_select(session, candidate.revision, candidate.index, &commit) == VIME_OK &&
             strcmp(commit, "你") == 0;
    vime_session_destroy(session);
    return ok;
}
