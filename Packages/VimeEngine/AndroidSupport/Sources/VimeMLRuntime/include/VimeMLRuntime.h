#ifndef VIMEML_RUNTIME_H
#define VIMEML_RUNTIME_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct VimeMLModel VimeMLModel;

/// Loads a `.vimeml` quantized weight file (block-32 symmetric INT8).
/// Returns NULL on error (missing file, bad magic, or invalid dimensions).
VimeMLModel* vimeml_load(const char* path);

/// Releases a loaded model handle and its worker pool.
void vimeml_free(VimeMLModel* model);

/// Model dimensions for output allocation.
int32_t vimeml_vocab_size(const VimeMLModel* model);
int32_t vimeml_num_layers(const VimeMLModel* model);
int32_t vimeml_num_heads(const VimeMLModel* model);
int32_t vimeml_head_dim(const VimeMLModel* model);

/// `prefix` function: B=1, T new tokens after prefix_length.
/// prefix_key / prefix_value: [9, 1, 6, P, 64] with given 5D strides (in floats).
/// out_new_key / out_new_value: contiguous [9, 1, 6, T, 64].
/// Returns 0 on success, non-zero on error.
int vimeml_prefix(
    VimeMLModel* model,
    int32_t T,
    const int32_t* input_ids,
    int32_t prefix_length,
    int32_t P,
    const float* prefix_key,
    const int32_t* pk_strides,
    const float* prefix_value,
    const int32_t* pv_strides,
    float* out_new_key,
    float* out_new_value);

/// `score` function: B rows of T tokens after shared prefix_length.
/// input_ids / targets: [B, T] with row/col strides (in int32).
/// out_target_logprobs: contiguous [B, T] float32.
/// Returns 0 on success, non-zero on error.
int vimeml_score(
    VimeMLModel* model,
    int32_t B,
    int32_t T,
    const int32_t* input_ids,
    const int32_t* id_strides,
    const int32_t* targets,
    const int32_t* tgt_strides,
    int32_t prefix_length,
    int32_t P,
    const float* prefix_key,
    const int32_t* pk_strides,
    const float* prefix_value,
    const int32_t* pv_strides,
    float* out_target_logprobs);

/// `scored` function: B rows of T tokens with per-row own KV cache + shared prefix.
/// Returns logsumexp [B], allowed_logits [B, K], new_key/new_value [9, B, 6, T, 64].
/// Returns 0 on success, non-zero on error.
int vimeml_scored(
    VimeMLModel* model,
    int32_t B,
    int32_t T,
    const int32_t* input_ids,
    const int32_t* id_strides,
    const int32_t* positions,
    int32_t pos_stride,
    int32_t S,
    const float* key_cache,
    const int32_t* kc_strides,
    const float* value_cache,
    const int32_t* vc_strides,
    int32_t prefix_length,
    int32_t P,
    const float* prefix_key,
    const int32_t* pk_strides,
    const float* prefix_value,
    const int32_t* pv_strides,
    int32_t K,
    const int32_t* allowed,
    float* out_logsumexp,
    float* out_allowed_logits,
    float* out_new_key,
    float* out_new_value);

/// `logits` function: B rows of T tokens with per-row own KV cache + shared prefix.
/// Returns full unnormalized logits [B, vocab_size] of the last token, plus new_key/new_value [9, B, 6, T, 64].
/// Returns 0 on success, non-zero on error.
int vimeml_logits(
    VimeMLModel* model,
    int32_t B,
    int32_t T,
    const int32_t* input_ids,
    const int32_t* id_strides,
    const int32_t* positions,
    int32_t pos_stride,
    int32_t S,
    const float* key_cache,
    const int32_t* kc_strides,
    const float* value_cache,
    const int32_t* vc_strides,
    int32_t prefix_length,
    int32_t P,
    const float* prefix_key,
    const int32_t* pk_strides,
    const float* prefix_value,
    const int32_t* pv_strides,
    float* out_logits,
    float* out_new_key,
    float* out_new_value);

#ifdef __cplusplus
}
#endif

#endif // VIMEML_RUNTIME_H
