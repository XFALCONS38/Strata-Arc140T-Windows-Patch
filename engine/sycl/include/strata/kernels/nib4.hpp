// sycl/include/strata/kernels/nib4.hpp - STRATA_EXP_NIB4=1 (igpu-exp, off by default): expert rows of the 3-bit
// i-quants kept as 4-bit codes in their VRAM slots.  A SYCL port of upstream's STRATA_EXPERT_NIBBLE idea
// (include/strata/core/expert_nibble.hpp, CUDA sm_60 and 2560 x 640 only) for this build's compiled geometry.
//
// Three converted roles:  IQ3_XXS gate/up (kernel type 10118), IQ3_S gate/up (10121), IQ3_S down (10221).
//
// WHY.  On the Arc 140T these kernels are held by the per-weight decode (grid lookups and sign tables), not by memory:
// kbench2/kbench3 (the engine's kernel shape, same dot math, bit-identical results) measured 1.5x at one and two
// tokens a row for IQ3_XXS gate/up.
//
// WHY IT IS LOSSLESS.  IQ3_XXS weights take the magnitudes 4,12,...,52,62 and IQ3_S the magnitudes 1,3,...,15, each
// with a sign - 16 values - so a weight is one 4-bit code (level | sign << 3).  The scale nibble and the fp16 d are
// kept as they are.  The kernel types run the production kernels (native_gu_kernel / native_down_kernel, row_entries,
// lanes_sum: the same lanes, order and float tail); only Multi<>::prep / Fmt<>::dot read the weights from the codes.
// The transcoder decodes each item exactly as Multi<18> / Multi<21> do, encodes it and decodes it back; a mismatch
// stops the start.  The prompt path gets the GGUF blob rebuilt from the slot (rebuild()), byte for byte the file's.
//
// A converted row (W values): [codes: W/32 items x 16 B][scales: one nibble per item][d: fp16 per 256], padded to a
// multiple of 16 bytes.  Item k's 16 bytes = 4 words; word j byte b: low nibble = code of weight 8j+b, high nibble =
// code of weight 8j+4+b (Multi's w[2j] and w[2j+1], byte b).  The slot: [gate rows][up rows][down rows], each part either
// converted or the GGUF bytes as they were.
//
// OFF IS TODAY: unset or 0, no table is built, slot_bytes(l) is the layout's blob_bytes(l), nothing branches.
#pragma once

#include "strata/kernels/cpu/expert_layout.hpp"
#include "strata/kernels/iq_kernels.hpp"

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

namespace strata::nib4 {

inline constexpr int kIQ3_XXS = 18, kIQ3_S = 21;
inline constexpr int kNibGuXXS = 10118;   ///< gate/up IQ3_XXS rows as codes (width n_embd)
inline constexpr int kNibGuS = 10121;     ///< gate/up IQ3_S rows as codes (width n_embd)
inline constexpr int kNibDownS = 10221;   ///< down IQ3_S rows as codes (width n_ff)
inline constexpr uint64_t kAlign = 256;

constexpr uint64_t row_codes(int64_t w) { return (uint64_t) w / 32 * 16; }
constexpr uint64_t row_scales(int64_t w) { return (uint64_t) w / 64; }
constexpr uint64_t row_bytes(int64_t w) { return (row_codes(w) + row_scales(w) + (uint64_t) w / 256 * 2 + 15) / 16 * 16; }
constexpr uint64_t raw_block(int type) { return type == kIQ3_XXS ? 98 : type == kIQ3_S ? 110 : 0; }

struct Layer {
    bool gu = false, down = false;    ///< which parts are converted
    int gu_type = -1, d_type = -1;    ///< the GGUF types
    uint64_t raw_bytes = 0;           ///< the GGUF blob (the pack and the file keep it)
    uint64_t gu_bytes = 0;            ///< the slot's gate + up part = the down part's offset
    uint64_t down_bytes = 0;          ///< the slot's down part
    uint64_t slot_bytes = 0;          ///< what the expert cache allocates per slot
    bool on() const { return gu || down; }
};

struct State {
    std::vector<Layer> layers;
    int n_gu = 0, n_down = 0;
    std::string note;
};
inline State& st() {
    static State s;
    return s;
}

/// STRATA_EXP_NIB4=1
inline bool asked() {
    static const bool a = [] { const char* v = std::getenv("STRATA_EXP_NIB4"); return v != nullptr && v[0] == '1'; }();
    return a;
}

inline bool plain(const strata::kernels::cpu::NativeFmt& f) {
    return f.n_embd % 256 == 0 && f.n_ff % 256 == 0 && f.up_off == (uint64_t) f.n_ff * f.gu_row && f.down_off == 2 * f.up_off &&
           f.bytes == f.down_off + (uint64_t) f.n_embd * f.d_row && f.tail_off == 0 && f.had_block == 0 && !f.had_gu && !f.had_d;
}
/// Whether layer `f`'s gate/up rows can be converted at the compiled width `ne` (the kernels fix it at compile time).
inline bool gu_eligible(const strata::kernels::cpu::NativeFmt& f, int64_t ne) {
    return plain(f) && (f.gu_type == kIQ3_XXS || f.gu_type == kIQ3_S) && f.n_embd == ne &&
           f.gu_row == (uint64_t) f.n_embd / 256 * raw_block(f.gu_type);
}
/// Whether layer `f`'s down rows can be converted at the compiled expert width `nff`.
inline bool down_eligible(const strata::kernels::cpu::NativeFmt& f, int64_t nff) {
    return plain(f) && f.d_type == kIQ3_S && f.n_ff == nff && f.d_row == (uint64_t) f.n_ff / 256 * raw_block(f.d_type);
}

inline Layer make(const strata::kernels::cpu::NativeFmt& f, bool gu, bool down) {
    Layer v;
    v.gu = gu;
    v.down = down;
    v.gu_type = f.gu_type;
    v.d_type = f.d_type;
    v.raw_bytes = f.bytes;
    v.gu_bytes = gu ? 2 * (uint64_t) f.n_ff * row_bytes(f.n_embd) : f.down_off;
    v.down_bytes = down ? (uint64_t) f.n_embd * row_bytes(f.n_ff) : f.bytes - f.down_off;
    v.slot_bytes = (v.gu_bytes + v.down_bytes + kAlign - 1) / kAlign * kAlign;
    return v;
}

/// Picks what to convert.  Candidates in order of expected gain per byte - IQ3_S down, IQ3_S gate/up, IQ3_XXS gate/up
/// (STRATA_EXP_NIB4_ROLES=down,gus,guxxs picks and orders them; STRATA_EXP_NIB4_LAYERS=a-b narrows the layers) - are
/// taken while the extra bytes of each layer's `per_layer[l]` slots stay within `extra_budget` (< 0: no limit).  Sets
/// the table; returns the number of parts converted.  Nothing happens without STRATA_EXP_NIB4=1.
inline int plan(const strata::kernels::cpu::ExpertLayout& lay, int64_t ne, int64_t nff, const std::vector<int64_t>& per_layer,
                int64_t extra_budget) {
    State& s = st();
    s.layers.assign((size_t) std::max<int64_t>(lay.n_layers, 0), Layer{});
    s.n_gu = s.n_down = 0;
    if (!asked() || !lay.native) return 0;
    long long a = 0, b = 1 << 30;
    if (const char* r = std::getenv("STRATA_EXP_NIB4_LAYERS"); r != nullptr && r[0] != '\0') std::sscanf(r, "%lld-%lld", &a, &b);
    std::vector<std::string> roles = {"down", "gus", "guxxs"};
    if (const char* r = std::getenv("STRATA_EXP_NIB4_ROLES"); r != nullptr && r[0] != '\0') {
        roles.clear();
        std::string cur;
        for (const char* p = r;; ++p) {
            if (*p == ',' || *p == '\0') { if (!cur.empty()) roles.push_back(cur); cur.clear(); if (*p == '\0') break; }
            else cur += *p;
        }
    }
    std::vector<bool> gu((size_t) lay.n_layers, false), down((size_t) lay.n_layers, false);
    auto al = [](uint64_t x) { return (int64_t) ((x + kAlign - 1) / kAlign * kAlign); };
    int64_t used = 0;
    for (const std::string& role : roles)
        for (int64_t l = 0; l < lay.n_layers && (size_t) l < lay.fmt.size(); ++l) {
            if (l < a || l > b) continue;
            const auto& f = lay.fmt[(size_t) l];
            const bool want_down = role == "down" && down_eligible(f, nff) && !down[(size_t) l];
            const bool want_gu = ((role == "gus" && f.gu_type == kIQ3_S) || (role == "guxxs" && f.gu_type == kIQ3_XXS)) &&
                                 gu_eligible(f, ne) && !gu[(size_t) l];
            if (!want_down && !want_gu) continue;
            const Layer before = make(f, gu[(size_t) l], down[(size_t) l]);
            const Layer after = make(f, gu[(size_t) l] || want_gu, down[(size_t) l] || want_down);
            const int64_t n = (size_t) l < per_layer.size() ? per_layer[(size_t) l] : 0;
            const int64_t extra = (al(after.slot_bytes) - al(before.slot_bytes)) * n;
            if (extra_budget >= 0 && used + extra > extra_budget) continue;
            used += extra;
            if (want_gu) { gu[(size_t) l] = true; ++s.n_gu; }
            if (want_down) { down[(size_t) l] = true; ++s.n_down; }
        }
    for (int64_t l = 0; l < lay.n_layers && (size_t) l < lay.fmt.size(); ++l)
        if (gu[(size_t) l] || down[(size_t) l]) s.layers[(size_t) l] = make(lay.fmt[(size_t) l], gu[(size_t) l], down[(size_t) l]);
    char buf[256];
    std::snprintf(buf, sizeof buf, "%d gate/up parts and %d down parts kept as 4-bit codes (+%.0f MiB of slots)", s.n_gu, s.n_down,
                  (double) used / 1048576.0);
    s.note = buf;
    return s.n_gu + s.n_down;
}

inline const Layer& layer(int64_t l) {
    static const Layer off;
    const auto& t = st().layers;
    return l >= 0 && (size_t) l < t.size() ? t[(size_t) l] : off;
}
inline bool any_on() { return st().n_gu + st().n_down > 0; }

/// Bytes of one of layer `l`'s VRAM slots (exactly the layout's blob bytes for a layer that is not converted).
inline uint64_t slot_bytes(int64_t l) {
    const Layer& v = layer(l);
    return v.on() ? v.slot_bytes : strata::kernels::cpu::expert_layout().blob_bytes(l);
}

/// The kernels' layout of layer `l`'s slot (native_expert_grouped); `f` is that layer's GGUF format.
inline strata::kernels::NativeExpertLayout kernel_layout(int64_t l, const strata::kernels::cpu::NativeFmt& f) {
    strata::kernels::NativeExpertLayout L = strata::kernels::native_expert_layout(f.gu_type, f.d_type, f.n_embd, f.n_ff);
    const Layer& v = layer(l);
    if (!v.on()) return L;
    if (v.gu) {
        L.gu_type = f.gu_type == kIQ3_XXS ? kNibGuXXS : kNibGuS;
        L.gu_row = (size_t) row_bytes(f.n_embd);
        L.up_off = (size_t) f.n_ff * L.gu_row;
    }
    L.down_off = (size_t) v.gu_bytes;
    if (v.down) {
        L.d_type = kNibDownS;
        L.d_row = (size_t) row_bytes(f.n_ff);
    }
    L.bytes = (size_t) (v.gu_bytes + v.down_bytes);
    return L;
}

/// A converted layer reached a path that would read or write its slot as GGUF blocks: say where and stop.
[[noreturn]] inline void fatal(int64_t l, const char* where) {
    std::fprintf(stderr, "strata: STRATA_EXP_NIB4: layer %lld (4-bit slots) reached %s, which reads or writes the slot as "
                         "GGUF blocks - stopping (unset STRATA_EXP_NIB4 to run without it)\n",
                 (long long) l, where != nullptr ? where : "?");
    std::fflush(stderr);
    std::abort();
}
inline void guard(int64_t l, const char* where) {
    if (layer(l).on()) fatal(l, where);
}

// ---- iq_kernels.dp.cpp

/// Host: one raw GGUF blob of layer `l` (format `f`) into its slot image `out` (slot_bytes long): converted parts
/// encoded with every item decoded back and compared, the other parts copied.  False (with `err`) on any mismatch.
bool encode(int64_t l, const strata::kernels::cpu::NativeFmt& f, const uint8_t* raw, uint8_t* out, std::string& err);

/// Device: the GGUF blob (f.bytes) of layer `l` rebuilt from its slot at `slot` into `dst`, on `stream` (a dpct queue).
void rebuild(int64_t l, const strata::kernels::cpu::NativeFmt& f, const uint8_t* slot, uint8_t* dst, void* stream);

}  // namespace strata::nib4
