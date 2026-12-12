#include "VimeMLRuntime.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <mutex>
#include <thread>
#include <vector>

#if defined(__ARM_NEON) || defined(__aarch64__)
#include <arm_neon.h>
#define VIMEML_NEON 1
#else
#define VIMEML_NEON 0
#endif

namespace {

constexpr uint32_t kBlockSize = 32;
constexpr float kScaleAttn = 0.125f; // 1.0 / sqrt(64)

struct FileHeader {
    char magic[4];
    uint32_t version;
    uint32_t vocab_size;
    uint32_t context_length;
    uint32_t d_model;
    uint32_t n_heads;
    uint32_t n_layers;
    uint32_t d_ff;
    uint32_t head_dim;
    uint32_t block_size;
    float norm_eps;
    uint32_t reserved[5];
};
static_assert(sizeof(FileHeader) == 64, "Header must be 64 bytes");

struct QMat {
    int rows = 0;
    int cols = 0;
    int n_blocks = 0; // cols / 32
    std::vector<int8_t> q;
    std::vector<float> s; // [rows * n_blocks]
};

struct LayerWeights {
    std::vector<float> attn_norm;
    QMat qkv;   // [3 * d_model, d_model]
    QMat proj;  // [d_model, d_model]
    std::vector<float> ffn_norm;
    QMat gate;  // [d_ff, d_model]
    QMat up;    // [d_ff, d_model]
    QMat down;  // [d_model, d_ff]
};

// Clean static-index thread pool (zero atomic contention).
class StaticPool {
public:
    explicit StaticPool(int n_threads) {
        n_total_ = std::max(1, n_threads);
        workers_.reserve(n_total_ - 1);
        for (int id = 1; id < n_total_; ++id) {
            workers_.emplace_back([this, id]() { loop(id); });
        }
    }

    ~StaticPool() {
        {
            std::lock_guard<std::mutex> lk(mu_);
            stop_ = true;
            ++gen_;
        }
        cv_.notify_all();
        for (auto& t : workers_) {
            if (t.joinable()) t.join();
        }
    }

    void parallel_for(int total, const std::function<void(int, int)>& fn) {
        if (total <= 0) return;
        if (n_total_ == 1 || total < 32) {
            fn(0, total);
            return;
        }
        const int chunks = std::min(n_total_, total);
        {
            std::lock_guard<std::mutex> lk(mu_);
            fn_ = &fn;
            total_ = total;
            chunks_ = chunks;
            active_workers_.store(chunks - 1, std::memory_order_relaxed);
            ++gen_;
        }
        cv_.notify_all();

        const int s0 = 0;
        const int e0 = (total + chunks - 1) / chunks;
        fn(s0, std::min(e0, total));

        if (chunks > 1) {
            std::unique_lock<std::mutex> lk(done_mu_);
            done_cv_.wait(lk, [this]() { return active_workers_.load(std::memory_order_acquire) == 0; });
        }
    }

private:
    void loop(int id) {
        uint64_t seen = 0;
        while (true) {
            const std::function<void(int, int)>* fn = nullptr;
            int total = 0;
            int chunks = 0;
            {
                std::unique_lock<std::mutex> lk(mu_);
                cv_.wait(lk, [this, seen]() { return gen_ != seen; });
                seen = gen_;
                if (stop_) return;
                if (id >= chunks_) continue;
                fn = fn_;
                total = total_;
                chunks = chunks_;
            }
            const int per = (total + chunks - 1) / chunks;
            const int s = id * per;
            const int e = std::min(total, s + per);
            if (s < e) (*fn)(s, e);
            if (active_workers_.fetch_sub(1, std::memory_order_acq_rel) == 1) {
                std::lock_guard<std::mutex> dlk(done_mu_);
                done_cv_.notify_one();
            }
        }
    }

    int n_total_ = 1;
    std::vector<std::thread> workers_;
    std::mutex mu_;
    std::condition_variable cv_;
    std::mutex done_mu_;
    std::condition_variable done_cv_;
    uint64_t gen_ = 0;
    bool stop_ = false;
    const std::function<void(int, int)>* fn_ = nullptr;
    int total_ = 0;
    int chunks_ = 0;
    std::atomic<int> active_workers_{0};
};

inline float dot_q8_f32(const int8_t* wq, const float* ws, const float* x, int nb) {
    float acc = 0.0f;
#if VIMEML_NEON
    for (int b = 0; b < nb; ++b) {
        const int8_t* wp = wq + b * 32;
        const float* xp = x + b * 32;
        const int8x16_t w0 = vld1q_s8(wp);
        const int8x16_t w1 = vld1q_s8(wp + 16);

        const int16x8_t w0_lo = vmovl_s8(vget_low_s8(w0));
        const int16x8_t w0_hi = vmovl_s8(vget_high_s8(w0));
        const int16x8_t w1_lo = vmovl_s8(vget_low_s8(w1));
        const int16x8_t w1_hi = vmovl_s8(vget_high_s8(w1));

        float32x4_t s0 = vmulq_f32(vcvtq_f32_s32(vmovl_s16(vget_low_s16(w0_lo))), vld1q_f32(xp));
        float32x4_t s1 = vmulq_f32(vcvtq_f32_s32(vmovl_s16(vget_high_s16(w0_lo))), vld1q_f32(xp + 4));
        float32x4_t s2 = vmulq_f32(vcvtq_f32_s32(vmovl_s16(vget_low_s16(w0_hi))), vld1q_f32(xp + 8));
        float32x4_t s3 = vmulq_f32(vcvtq_f32_s32(vmovl_s16(vget_high_s16(w0_hi))), vld1q_f32(xp + 12));

        s0 = vfmaq_f32(s0, vcvtq_f32_s32(vmovl_s16(vget_low_s16(w1_lo))), vld1q_f32(xp + 16));
        s1 = vfmaq_f32(s1, vcvtq_f32_s32(vmovl_s16(vget_high_s16(w1_lo))), vld1q_f32(xp + 20));
        s2 = vfmaq_f32(s2, vcvtq_f32_s32(vmovl_s16(vget_low_s16(w1_hi))), vld1q_f32(xp + 24));
        s3 = vfmaq_f32(s3, vcvtq_f32_s32(vmovl_s16(vget_high_s16(w1_hi))), vld1q_f32(xp + 28));

        float32x4_t sum = vaddq_f32(vaddq_f32(s0, s1), vaddq_f32(s2, s3));
        acc += vaddvq_f32(sum) * ws[b];
    }
#else
    for (int b = 0; b < nb; ++b) {
        float sum = 0.0f;
        const int8_t* wp = wq + b * 32;
        const float* xp = x + b * 32;
        for (int i = 0; i < 32; ++i) sum += static_cast<float>(wp[i]) * xp[i];
        acc += sum * ws[b];
    }
#endif
    return acc;
}

inline void dot4_q8_f32(
    const int8_t* wq,
    const float* ws,
    const float* x0,
    const float* x1,
    const float* x2,
    const float* x3,
    int nb,
    float& o0,
    float& o1,
    float& o2,
    float& o3) {
    float a0 = 0.0f, a1 = 0.0f, a2 = 0.0f, a3 = 0.0f;
#if VIMEML_NEON
    for (int b = 0; b < nb; ++b) {
        const int8_t* wp = wq + b * 32;
        const int8x16_t wb0 = vld1q_s8(wp);
        const int8x16_t wb1 = vld1q_s8(wp + 16);
        const int16x8_t w0_lo = vmovl_s8(vget_low_s8(wb0));
        const int16x8_t w0_hi = vmovl_s8(vget_high_s8(wb0));
        const int16x8_t w1_lo = vmovl_s8(vget_low_s8(wb1));
        const int16x8_t w1_hi = vmovl_s8(vget_high_s8(wb1));

        const float32x4_t wf0 = vcvtq_f32_s32(vmovl_s16(vget_low_s16(w0_lo)));
        const float32x4_t wf1 = vcvtq_f32_s32(vmovl_s16(vget_high_s16(w0_lo)));
        const float32x4_t wf2 = vcvtq_f32_s32(vmovl_s16(vget_low_s16(w0_hi)));
        const float32x4_t wf3 = vcvtq_f32_s32(vmovl_s16(vget_high_s16(w0_hi)));
        const float32x4_t wf4 = vcvtq_f32_s32(vmovl_s16(vget_low_s16(w1_lo)));
        const float32x4_t wf5 = vcvtq_f32_s32(vmovl_s16(vget_high_s16(w1_lo)));
        const float32x4_t wf6 = vcvtq_f32_s32(vmovl_s16(vget_low_s16(w1_hi)));
        const float32x4_t wf7 = vcvtq_f32_s32(vmovl_s16(vget_high_s16(w1_hi)));

        const float sc = ws[b];
        const int off = b * 32;
        auto acc_row = [&](const float* xp) -> float {
            float32x4_t s0 = vmulq_f32(wf0, vld1q_f32(xp + off));
            float32x4_t s1 = vmulq_f32(wf1, vld1q_f32(xp + off + 4));
            float32x4_t s2 = vmulq_f32(wf2, vld1q_f32(xp + off + 8));
            float32x4_t s3 = vmulq_f32(wf3, vld1q_f32(xp + off + 12));
            s0 = vfmaq_f32(s0, wf4, vld1q_f32(xp + off + 16));
            s1 = vfmaq_f32(s1, wf5, vld1q_f32(xp + off + 20));
            s2 = vfmaq_f32(s2, wf6, vld1q_f32(xp + off + 24));
            s3 = vfmaq_f32(s3, wf7, vld1q_f32(xp + off + 28));
            return vaddvq_f32(vaddq_f32(vaddq_f32(s0, s1), vaddq_f32(s2, s3))) * sc;
        };
        a0 += acc_row(x0);
        a1 += acc_row(x1);
        a2 += acc_row(x2);
        a3 += acc_row(x3);
    }
#else
    a0 = dot_q8_f32(wq, ws, x0, nb);
    a1 = dot_q8_f32(wq, ws, x1, nb);
    a2 = dot_q8_f32(wq, ws, x2, nb);
    a3 = dot_q8_f32(wq, ws, x3, nb);
#endif
    o0 = a0; o1 = a1; o2 = a2; o3 = a3;
}

inline float dot_f32(const float* a, const float* b, int n) {
#if VIMEML_NEON
    float32x4_t s0 = vdupq_n_f32(0.0f);
    float32x4_t s1 = vdupq_n_f32(0.0f);
    int i = 0;
    for (; i + 8 <= n; i += 8) {
        s0 = vfmaq_f32(s0, vld1q_f32(a + i), vld1q_f32(b + i));
        s1 = vfmaq_f32(s1, vld1q_f32(a + i + 4), vld1q_f32(b + i + 4));
    }
    float acc = vaddvq_f32(vaddq_f32(s0, s1));
    for (; i < n; ++i) acc += a[i] * b[i];
    return acc;
#else
    float acc = 0.0f;
    for (int i = 0; i < n; ++i) acc += a[i] * b[i];
    return acc;
#endif
}

inline void axpy_f32(float* dst, const float* src, float w, int n) {
#if VIMEML_NEON
    const float32x4_t vw = vdupq_n_f32(w);
    int i = 0;
    for (; i + 8 <= n; i += 8) {
        vst1q_f32(dst + i, vfmaq_f32(vld1q_f32(dst + i), vld1q_f32(src + i), vw));
        vst1q_f32(dst + i + 4, vfmaq_f32(vld1q_f32(dst + i + 4), vld1q_f32(src + i + 4), vw));
    }
    for (; i < n; ++i) dst[i] += w * src[i];
#else
    for (int i = 0; i < n; ++i) dst[i] += w * src[i];
#endif
}

inline void rmsnorm_row(const float* x, const float* w, float* out, int d, float eps) {
    float ss = dot_f32(x, x, d);
    const float inv = 1.0f / std::sqrt(ss / static_cast<float>(d) + eps);
#if VIMEML_NEON
    const float32x4_t vinv = vdupq_n_f32(inv);
    int i = 0;
    for (; i + 4 <= d; i += 4) {
        float32x4_t vx = vld1q_f32(x + i);
        float32x4_t vw = vld1q_f32(w + i);
        vst1q_f32(out + i, vmulq_f32(vmulq_f32(vx, vinv), vw));
    }
    for (; i < d; ++i) out[i] = x[i] * inv * w[i];
#else
    for (int i = 0; i < d; ++i) out[i] = x[i] * inv * w[i];
#endif
}

inline void dequant_row(const QMat& mat, int row, float* out) {
    const int nb = mat.n_blocks;
    const int8_t* q = mat.q.data() + static_cast<size_t>(row) * mat.cols;
    const float* s = mat.s.data() + static_cast<size_t>(row) * nb;
    for (int b = 0; b < nb; ++b) {
        const float sc = s[b];
        const int8_t* qb = q + b * 32;
        float* ob = out + b * 32;
        for (int i = 0; i < 32; ++i) ob[i] = static_cast<float>(qb[i]) * sc;
    }
}

bool read_exact(FILE* f, void* buf, size_t bytes) {
    return bytes == 0 || std::fread(buf, 1, bytes, f) == bytes;
}

bool read_qmat(FILE* f, QMat& m, int rows, int cols) {
    if (cols % kBlockSize != 0) return false;
    m.rows = rows;
    m.cols = cols;
    m.n_blocks = cols / kBlockSize;
    m.q.resize(static_cast<size_t>(rows) * cols);
    m.s.resize(static_cast<size_t>(rows) * m.n_blocks);
    return read_exact(f, m.q.data(), m.q.size() * sizeof(int8_t)) &&
           read_exact(f, m.s.data(), m.s.size() * sizeof(float));
}

} // namespace

struct VimeMLModel {
    FileHeader cfg{};
    std::vector<float> pos_emb; // [context_length * d_model]
    QMat tok_emb;               // [vocab_size, d_model] (tied with lm_head)
    std::vector<LayerWeights> layers;
    std::vector<float> final_norm;

    StaticPool pool;
    std::mutex call_mu; // Serializes scratch buffer use across calls (modelQueue is serial, mutex guarantees safety).

    // Reusable scratch buffers
    std::vector<float> hidden;
    std::vector<float> norm_buf;
    std::vector<float> qkv_buf;
    std::vector<float> attn_out;
    std::vector<float> proj_out;
    std::vector<float> gate_buf;
    std::vector<float> up_buf;
    std::vector<float> swiglu_buf;
    std::vector<float> logits_scratch;

    explicit VimeMLModel(int n_threads) : pool(n_threads) {}

    // Computes out[M, N] = X[M, K] @ W[N, K]^T (W8A32: block-32 INT8 weights, FP32 activations)
    void matmul_q8(int M, const float* x, const QMat& W, float* out) {
        const int N = W.rows;
        const int K = W.cols;
        const int nb = W.n_blocks;
        pool.parallel_for(N, [&](int r0, int r1) {
            for (int r = r0; r < r1; ++r) {
                const int8_t* wq_r = W.q.data() + static_cast<size_t>(r) * K;
                const float* ws_r = W.s.data() + static_cast<size_t>(r) * nb;
                int m = 0;
                for (; m + 4 <= M; m += 4) {
                    float o0, o1, o2, o3;
                    dot4_q8_f32(
                        wq_r, ws_r,
                        x + static_cast<size_t>(m) * K,
                        x + static_cast<size_t>(m + 1) * K,
                        x + static_cast<size_t>(m + 2) * K,
                        x + static_cast<size_t>(m + 3) * K,
                        nb, o0, o1, o2, o3);
                    out[static_cast<size_t>(m) * N + r] = o0;
                    out[static_cast<size_t>(m + 1) * N + r] = o1;
                    out[static_cast<size_t>(m + 2) * N + r] = o2;
                    out[static_cast<size_t>(m + 3) * N + r] = o3;
                }
                for (; m < M; ++m) {
                    out[static_cast<size_t>(m) * N + r] =
                        dot_q8_f32(wq_r, ws_r, x + static_cast<size_t>(m) * K, nb);
                }
            }
        });
    }

    // Runs all 9 layers on [B, T] tokens.
    // If out_new_key/value are non-null, writes contiguous [9, B, 6, T, 64].
    // If key_cache/value_cache are non-null, also attends to per-row own slots [0..<positions[b]].
    int forward_layers(
        int32_t B,
        int32_t T,
        const int32_t* input_ids,
        const int32_t* id_strides,
        const int32_t* positions, // nullable (0 when null)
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
        float* out_new_key,
        float* out_new_value) {
        const int D = static_cast<int>(cfg.d_model);
        const int H = static_cast<int>(cfg.n_heads);
        const int HD = static_cast<int>(cfg.head_dim);
        const int FF = static_cast<int>(cfg.d_ff);
        const int L = static_cast<int>(cfg.n_layers);
        const int M = B * T;

        hidden.resize(static_cast<size_t>(M) * D);
        norm_buf.resize(static_cast<size_t>(M) * D);
        qkv_buf.resize(static_cast<size_t>(M) * (3 * D));
        attn_out.resize(static_cast<size_t>(M) * D);
        proj_out.resize(static_cast<size_t>(M) * D);
        gate_buf.resize(static_cast<size_t>(M) * FF);
        up_buf.resize(static_cast<size_t>(M) * FF);
        swiglu_buf.resize(static_cast<size_t>(M) * FF);

        // 1. Token + Position Embeddings
        for (int b = 0; b < B; ++b) {
            const int32_t own_pos = positions ? positions[b * pos_stride] : 0;
            const int32_t start = prefix_length + own_pos;
            for (int t = 0; t < T; ++t) {
                const int32_t tid = input_ids[b * id_strides[0] + t * id_strides[1]];
                const int32_t pos = start + t;
                if (tid < 0 || tid >= static_cast<int32_t>(cfg.vocab_size) ||
                    pos < 0 || pos >= static_cast<int32_t>(cfg.context_length)) {
                    return -1;
                }
                float* h = hidden.data() + static_cast<size_t>(b * T + t) * D;
                dequant_row(tok_emb, tid, h);
                const float* pe = pos_emb.data() + static_cast<size_t>(pos) * D;
                for (int d = 0; d < D; ++d) h[d] += pe[d];
            }
        }

        const bool has_private = (key_cache != nullptr && value_cache != nullptr && positions != nullptr);
        std::vector<float> scores_buf(static_cast<size_t>(std::max(1, prefix_length + S + T)));
        std::vector<float> k_cur(static_cast<size_t>(B) * H * T * HD);
        std::vector<float> v_cur(static_cast<size_t>(B) * H * T * HD);

        // 2. 9 Transformer Layers
        for (int l = 0; l < L; ++l) {
            const LayerWeights& lw = layers[l];

            // RMSNorm
            for (int m = 0; m < M; ++m) {
                float* n_row = norm_buf.data() + static_cast<size_t>(m) * D;
                rmsnorm_row(hidden.data() + static_cast<size_t>(m) * D, lw.attn_norm.data(), n_row, D, cfg.norm_eps);
            }

            // QKV projection: [M, 3*D]
            matmul_q8(M, norm_buf.data(), lw.qkv, qkv_buf.data());

            // Rearrange K, V to [B, H, T, HD] and optionally copy to out_new_key/value [L, B, H, T, HD]
            for (int b = 0; b < B; ++b) {
                for (int t = 0; t < T; ++t) {
                    const float* qkv = qkv_buf.data() + static_cast<size_t>(b * T + t) * (3 * D);
                    const float* k_src = qkv + D;
                    const float* v_src = qkv + 2 * D;
                    for (int h = 0; h < H; ++h) {
                        const size_t dst_off = ((static_cast<size_t>(b) * H + h) * T + t) * HD;
                        std::memcpy(k_cur.data() + dst_off, k_src + h * HD, HD * sizeof(float));
                        std::memcpy(v_cur.data() + dst_off, v_src + h * HD, HD * sizeof(float));
                    }
                }
            }
            if (out_new_key && out_new_value) {
                const size_t layer_floats = static_cast<size_t>(B) * H * T * HD;
                std::memcpy(out_new_key + static_cast<size_t>(l) * layer_floats, k_cur.data(), layer_floats * sizeof(float));
                std::memcpy(out_new_value + static_cast<size_t>(l) * layer_floats, v_cur.data(), layer_floats * sizeof(float));
            }

            // Multi-head attention across (prefix + own_cache + causal new)
            const int total_bh = B * H;
            pool.parallel_for(total_bh, [&](int bh0, int bh1) {
                std::vector<float> local_scores(static_cast<size_t>(prefix_length + S + T + 4));
                std::vector<float> local_acc(HD);
                for (int bh = bh0; bh < bh1; ++bh) {
                    const int b = bh / H;
                    const int h = bh % H;
                    const int own_len = has_private ? std::min<int>(positions[b * pos_stride], S) : 0;
                    const int valid_p = std::min<int>(prefix_length, P);

                    for (int t = 0; t < T; ++t) {
                        const float* q_vec = qkv_buf.data() + static_cast<size_t>(b * T + t) * (3 * D) + h * HD;
                        const int n_total = valid_p + own_len + (t + 1);
                        float max_s = -1e30f;
                        int idx = 0;

                        // (a) Prefix keys: (9, 1, 6, P, 64)
                        if (valid_p > 0) {
                            const float* pk_base = prefix_key + l * pk_strides[0] + h * pk_strides[2];
                            const int ps3 = pk_strides[3];
                            for (int p = 0; p < valid_p; ++p) {
                                float s = dot_f32(q_vec, pk_base + p * ps3, HD) * kScaleAttn;
                                local_scores[idx++] = s;
                                if (s > max_s) max_s = s;
                            }
                        }

                        // (b) Private own keys: (9, B, 6, S, 64)
                        if (own_len > 0) {
                            const float* kc_base = key_cache + l * kc_strides[0] + b * kc_strides[1] + h * kc_strides[2];
                            const int ks3 = kc_strides[3];
                            for (int s_i = 0; s_i < own_len; ++s_i) {
                                float s = dot_f32(q_vec, kc_base + s_i * ks3, HD) * kScaleAttn;
                                local_scores[idx++] = s;
                                if (s > max_s) max_s = s;
                            }
                        }

                        // (c) Causal new keys: [B, H, T, HD]
                        const float* kn_base = k_cur.data() + (static_cast<size_t>(b) * H + h) * T * HD;
                        for (int j = 0; j <= t; ++j) {
                            float s = dot_f32(q_vec, kn_base + j * HD, HD) * kScaleAttn;
                            local_scores[idx++] = s;
                            if (s > max_s) max_s = s;
                        }

                        // Softmax weights + weighted sum of values
                        float sum_w = 0.0f;
                        for (int i = 0; i < n_total; ++i) {
                            float w = std::exp(local_scores[i] - max_s);
                            local_scores[i] = w;
                            sum_w += w;
                        }
                        const float inv_sum = 1.0f / sum_w;
                        std::fill(local_acc.begin(), local_acc.end(), 0.0f);

                        idx = 0;
                        if (valid_p > 0) {
                            const float* pv_base = prefix_value + l * pv_strides[0] + h * pv_strides[2];
                            const int pvs3 = pv_strides[3];
                            for (int p = 0; p < valid_p; ++p) {
                                axpy_f32(local_acc.data(), pv_base + p * pvs3, local_scores[idx++] * inv_sum, HD);
                            }
                        }
                        if (own_len > 0) {
                            const float* vc_base = value_cache + l * vc_strides[0] + b * vc_strides[1] + h * vc_strides[2];
                            const int vs3 = vc_strides[3];
                            for (int s_i = 0; s_i < own_len; ++s_i) {
                                axpy_f32(local_acc.data(), vc_base + s_i * vs3, local_scores[idx++] * inv_sum, HD);
                            }
                        }
                        const float* vn_base = v_cur.data() + (static_cast<size_t>(b) * H + h) * T * HD;
                        for (int j = 0; j <= t; ++j) {
                            axpy_f32(local_acc.data(), vn_base + j * HD, local_scores[idx++] * inv_sum, HD);
                        }

                        float* out_dst = attn_out.data() + static_cast<size_t>(b * T + t) * D + h * HD;
                        std::memcpy(out_dst, local_acc.data(), HD * sizeof(float));
                    }
                }
            });

            // Output projection + residual
            matmul_q8(M, attn_out.data(), lw.proj, proj_out.data());
            for (size_t i = 0; i < static_cast<size_t>(M) * D; ++i) hidden[i] += proj_out[i];

            // FFN: RMSNorm -> SwiGLU(gate, up) -> down + residual
            for (int m = 0; m < M; ++m) {
                float* n_row = norm_buf.data() + static_cast<size_t>(m) * D;
                rmsnorm_row(hidden.data() + static_cast<size_t>(m) * D, lw.ffn_norm.data(), n_row, D, cfg.norm_eps);
            }
            matmul_q8(M, norm_buf.data(), lw.gate, gate_buf.data());
            matmul_q8(M, norm_buf.data(), lw.up, up_buf.data());
            for (int m = 0; m < M; ++m) {
                const float* g = gate_buf.data() + static_cast<size_t>(m) * FF;
                const float* u = up_buf.data() + static_cast<size_t>(m) * FF;
                float* sw = swiglu_buf.data() + static_cast<size_t>(m) * FF;
                for (int i = 0; i < FF; ++i) {
                    const float gv = g[i];
                    sw[i] = (gv / (1.0f + std::exp(-gv))) * u[i];
                }
            }
            matmul_q8(M, swiglu_buf.data(), lw.down, proj_out.data());
            for (size_t i = 0; i < static_cast<size_t>(M) * D; ++i) hidden[i] += proj_out[i];
        }
        return 0;
    }
};

extern "C" {

VimeMLModel* vimeml_load(const char* path) {
    if (!path) return nullptr;
    FILE* f = std::fopen(path, "rb");
    if (!f) return nullptr;

    FileHeader hdr{};
    if (!read_exact(f, &hdr, sizeof(hdr)) ||
        std::memcmp(hdr.magic, "VML1", 4) != 0 ||
        hdr.version != 1 ||
        hdr.block_size != kBlockSize ||
        hdr.d_model % kBlockSize != 0 ||
        hdr.d_ff % kBlockSize != 0 ||
        hdr.head_dim != 64) {
        std::fclose(f);
        return nullptr;
    }

    unsigned int hw = std::thread::hardware_concurrency();
    int n_threads = hw > 0 ? std::min<int>(4, static_cast<int>(hw)) : 4;
    auto* m = new VimeMLModel(n_threads);
    m->cfg = hdr;

    const int V = static_cast<int>(hdr.vocab_size);
    const int C = static_cast<int>(hdr.context_length);
    const int D = static_cast<int>(hdr.d_model);
    const int L = static_cast<int>(hdr.n_layers);
    const int FF = static_cast<int>(hdr.d_ff);

    m->pos_emb.resize(static_cast<size_t>(C) * D);
    bool ok = read_exact(f, m->pos_emb.data(), m->pos_emb.size() * sizeof(float));
    if (ok) ok = read_qmat(f, m->tok_emb, V, D);

    m->layers.resize(L);
    for (int l = 0; ok && l < L; ++l) {
        auto& lw = m->layers[l];
        lw.attn_norm.resize(D);
        lw.ffn_norm.resize(D);
        ok = read_exact(f, lw.attn_norm.data(), D * sizeof(float)) &&
             read_qmat(f, lw.qkv, 3 * D, D) &&
             read_qmat(f, lw.proj, D, D) &&
             read_exact(f, lw.ffn_norm.data(), D * sizeof(float)) &&
             read_qmat(f, lw.gate, FF, D) &&
             read_qmat(f, lw.up, FF, D) &&
             read_qmat(f, lw.down, D, FF);
    }

    m->final_norm.resize(D);
    if (ok) ok = read_exact(f, m->final_norm.data(), D * sizeof(float));
    std::fclose(f);

    if (!ok) {
        delete m;
        return nullptr;
    }
    return m;
}

void vimeml_free(VimeMLModel* model) {
    delete model;
}

int32_t vimeml_vocab_size(const VimeMLModel* model) { return model ? static_cast<int32_t>(model->cfg.vocab_size) : 0; }
int32_t vimeml_num_layers(const VimeMLModel* model) { return model ? static_cast<int32_t>(model->cfg.n_layers) : 0; }
int32_t vimeml_num_heads(const VimeMLModel* model) { return model ? static_cast<int32_t>(model->cfg.n_heads) : 0; }
int32_t vimeml_head_dim(const VimeMLModel* model) { return model ? static_cast<int32_t>(model->cfg.head_dim) : 0; }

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
    float* out_new_value) {
    if (!model || T <= 0 || !input_ids || !out_new_key || !out_new_value) return -1;
    std::lock_guard<std::mutex> lk(model->call_mu);
    const int32_t id_st[2] = {T, 1};
    return model->forward_layers(
        1, T, input_ids, id_st,
        nullptr, 0, 0, nullptr, nullptr, nullptr, nullptr,
        prefix_length, P, prefix_key, pk_strides, prefix_value, pv_strides,
        out_new_key, out_new_value);
}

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
    float* out_target_logprobs) {
    if (!model || B <= 0 || T <= 0 || !input_ids || !targets || !out_target_logprobs) return -1;
    std::lock_guard<std::mutex> lk(model->call_mu);
    int rc = model->forward_layers(
        B, T, input_ids, id_strides,
        nullptr, 0, 0, nullptr, nullptr, nullptr, nullptr,
        prefix_length, P, prefix_key, pk_strides, prefix_value, pv_strides,
        nullptr, nullptr);
    if (rc != 0) return rc;

    const int D = static_cast<int>(model->cfg.d_model);
    const int V = static_cast<int>(model->cfg.vocab_size);
    const int nb = D / kBlockSize;
    const int M = B * T;

    // Quantize final-normed hidden states for all M positions
    for (int m = 0; m < M; ++m) {
        float* n_row = model->norm_buf.data() + static_cast<size_t>(m) * D;
        rmsnorm_row(model->hidden.data() + static_cast<size_t>(m) * D,
                    model->final_norm.data(), n_row, D, model->cfg.norm_eps);
    }

    // Parallelize across M rows (each row computes full V logits on the fly -> tiny memory!)
    // When M is small (e.g. M <= 8), parallelize across V instead via logits_scratch.
    if (M <= 8) {
        model->logits_scratch.resize(static_cast<size_t>(M) * V);
        model->matmul_q8(M, model->norm_buf.data(), model->tok_emb, model->logits_scratch.data());
        for (int b = 0; b < B; ++b) {
            for (int t = 0; t < T; ++t) {
                const int m = b * T + t;
                const int32_t tgt = targets[b * tgt_strides[0] + t * tgt_strides[1]];
                if (tgt < 0 || tgt >= V) return -2;
                const float* row = model->logits_scratch.data() + static_cast<size_t>(m) * V;
                float mx = row[0];
                for (int v = 1; v < V; ++v) if (row[v] > mx) mx = row[v];
                double sum = 0.0;
                for (int v = 0; v < V; ++v) sum += std::exp(static_cast<double>(row[v] - mx));
                float lse = mx + static_cast<float>(std::log(sum));
                out_target_logprobs[m] = row[tgt] - lse;
            }
        }
    } else {
        std::atomic<int> err{0};
        model->pool.parallel_for(M, [&](int m0, int m1) {
            std::vector<float> row_logits(V);
            for (int m = m0; m < m1; ++m) {
                const int b = m / T;
                const int t = m % T;
                const int32_t tgt = targets[b * tgt_strides[0] + t * tgt_strides[1]];
                if (tgt < 0 || tgt >= V) { err.store(-2); return; }
                const float* x_row = model->norm_buf.data() + static_cast<size_t>(m) * D;
                float mx = -1e30f;
                for (int v = 0; v < V; ++v) {
                    float val = dot_q8_f32(model->tok_emb.q.data() + static_cast<size_t>(v) * D,
                                           model->tok_emb.s.data() + static_cast<size_t>(v) * nb,
                                           x_row, nb);
                    row_logits[v] = val;
                    if (val > mx) mx = val;
                }
                double sum = 0.0;
                for (int v = 0; v < V; ++v) sum += std::exp(static_cast<double>(row_logits[v] - mx));
                float lse = mx + static_cast<float>(std::log(sum));
                out_target_logprobs[m] = row_logits[tgt] - lse;
            }
        });
        if (err.load() != 0) return err.load();
    }
    return 0;
}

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
    float* out_new_value) {
    if (!model || B <= 0 || T <= 0 || K <= 0 || !input_ids || !positions || !allowed ||
        !out_logsumexp || !out_allowed_logits || !out_new_key || !out_new_value) return -1;
    std::lock_guard<std::mutex> lk(model->call_mu);
    int rc = model->forward_layers(
        B, T, input_ids, id_strides,
        positions, pos_stride, S, key_cache, kc_strides, value_cache, vc_strides,
        prefix_length, P, prefix_key, pk_strides, prefix_value, pv_strides,
        out_new_key, out_new_value);
    if (rc != 0) return rc;

    const int D = static_cast<int>(model->cfg.d_model);
    const int V = static_cast<int>(model->cfg.vocab_size);

    // Final norm on the LAST token `T - 1` of each row `b in 0..<B`
    for (int b = 0; b < B; ++b) {
        const float* h_last = model->hidden.data() + static_cast<size_t>(b * T + (T - 1)) * D;
        float* n_row = model->norm_buf.data() + static_cast<size_t>(b) * D;
        rmsnorm_row(h_last, model->final_norm.data(), n_row, D, model->cfg.norm_eps);
    }

    model->logits_scratch.resize(static_cast<size_t>(B) * V);
    model->matmul_q8(B, model->norm_buf.data(), model->tok_emb, model->logits_scratch.data());

    for (int b = 0; b < B; ++b) {
        const float* row = model->logits_scratch.data() + static_cast<size_t>(b) * V;
        float mx = row[0];
        for (int v = 1; v < V; ++v) if (row[v] > mx) mx = row[v];
        double sum = 0.0;
        for (int v = 0; v < V; ++v) sum += std::exp(static_cast<double>(row[v] - mx));
        out_logsumexp[b] = mx + static_cast<float>(std::log(sum));
        float* dst = out_allowed_logits + static_cast<size_t>(b) * K;
        for (int k = 0; k < K; ++k) {
            const int32_t aid = allowed[k];
            if (aid < 0 || aid >= V) return -2;
            dst[k] = row[aid];
        }
    }
    return 0;
}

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
    float* out_new_value) {
    if (!model || B <= 0 || T <= 0 || !input_ids || !positions || !out_logits || !out_new_key || !out_new_value) return -1;
    std::lock_guard<std::mutex> lk(model->call_mu);
    int rc = model->forward_layers(
        B, T, input_ids, id_strides,
        positions, pos_stride, S, key_cache, kc_strides, value_cache, vc_strides,
        prefix_length, P, prefix_key, pk_strides, prefix_value, pv_strides,
        out_new_key, out_new_value);
    if (rc != 0) return rc;

    const int D = static_cast<int>(model->cfg.d_model);
    for (int b = 0; b < B; ++b) {
        const float* h_last = model->hidden.data() + static_cast<size_t>(b * T + (T - 1)) * D;
        float* n_row = model->norm_buf.data() + static_cast<size_t>(b) * D;
        rmsnorm_row(h_last, model->final_norm.data(), n_row, D, model->cfg.norm_eps);
    }
    model->matmul_q8(B, model->norm_buf.data(), model->tok_emb, out_logits);
    return 0;
}

} // extern "C"
