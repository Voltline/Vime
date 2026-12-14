#ifndef VIME_SCORER_H
#define VIME_SCORER_H
#include <vime/vime.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Link the optional vime-model library. Use VIME_ZH for zh-v2 and VIME_JA
   for ja-v6. Load a trusted VML1 weight file and its matched tokenizer.
   Serialize each scorer on its own worker, separate from session access. */
typedef struct vime_scorer vime_scorer;
vime_status vime_scorer_open(uint32_t language, const char *weights, const char *tokenizer,
                             vime_scorer **out);
void vime_scorer_close(vime_scorer *scorer);
/* Forget cached context between fields. Close to release model and workers. */
void vime_scorer_reset(vime_scorer *scorer);
/* Inputs are copies from one vime_rank_batch (2..16 rows). Supply hiragana
   for Japanese and an empty reading for Chinese. Returns natural log
   probabilities, higher is better. A failed batch leaves scores unchanged.
   Do not submit private input. */
vime_status vime_scorer_score(vime_scorer *scorer, const char *context, const char *reading,
                              const char *const *texts, uint32_t count, float *scores);

#ifdef __cplusplus
}
#endif
#endif
