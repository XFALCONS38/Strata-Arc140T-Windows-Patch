// kbench: IQ3_XXS expert-row read patterns on an Intel GPU (SYCL).  Same decode + dp4a math in every mode; prints GB/s of
// weight bytes and checks the results are bit-identical.
// A = block layout, 2-byte loads (as get_int_b2)          D = block layout, aligned 4-byte loads + funnel shift (what the engine does)
// B = planar repacked row (qs | aux | d), 8/4-byte loads  E = B + lookup table in shared local memory, persistent work-groups
// F = B without table lookups (not a real decode: an upper bound)
// Usage: kbench.exe [rows=600000] [work-groups for E=256]
#include <sycl/sycl.hpp>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <vector>
#include <random>

constexpr int BS = 98, NB = 8, ROWB = BS * NB, E = 2;
struct q8 { sycl::half d, s; int8_t qs[32]; };   // 36 bytes

static inline int dp4a(int a, int b, int c) {
    const int8_t* x = (const int8_t*)&a; const int8_t* y = (const int8_t*)&b;
    return c + x[0]*y[0] + x[1]*y[1] + x[2]*y[2] + x[3]*y[3];
}
static inline uint32_t ld2(const uint8_t* p) {   // two 16-bit loads
    const uint16_t* q = (const uint16_t*)p; return uint32_t(q[0]) | (uint32_t(q[1]) << 16);
}
static inline uint32_t ksign(uint32_t s7) {      // 7 sign bits + parity -> 8 sign bits as bytes mask source
    uint32_t s = s7 | ((sycl::popcount(s7) & 1) << 7); return s;
}
static inline int apply(uint32_t g, uint32_t s) { // SWAR: negate the bytes of g (all < 128) whose sign bit is set
    const uint32_t t = ((s & 15u) * 0x00204081u) & 0x01010101u, m = t * 0xFFu;
    return int((g ^ m) + t);
}

static int PWG = 256;
template <int MODE>
void run(sycl::queue& q, const uint8_t* w, const q8* x, const uint32_t* grid, float* out, int rows, int iters,
         double& gbs, double& ms) {
    const size_t nwg = MODE == 3 ? (size_t)PWG : (size_t)(rows + 31) / 32;
    auto k = [&] {
        return q.submit([&](sycl::handler& h) {
          sycl::local_accessor<uint32_t, 1> sg(sycl::range<1>(256), h);
          h.parallel_for(sycl::nd_range<1>(nwg * 256, 256), [=](sycl::nd_item<1> it) [[sycl::reqd_sub_group_size(16)]] {
            const int lid = it.get_local_id(0), rib = lid / 8, sub = lid % 8;
            const uint32_t* G = grid;
            if constexpr (MODE == 3) { sg[lid] = grid[lid]; sycl::group_barrier(it.get_group()); G = &sg[0]; }
            for (int row = it.get_group(0) * 32 + rib; row < rows; row += (MODE == 3 ? (int)nwg * 32 : rows)) {
            const uint8_t* r = w + (size_t)row * ROWB;
            float acc[E] = {0, 0};
            for (int kb = 0; kb < NB; ++kb) {
                uint32_t q0, q1, aux; float d;
                if constexpr (MODE == 0) {
                    const uint8_t* b = r + kb * BS;
                    q0 = ld2(b + 2 + 8 * sub); q1 = ld2(b + 6 + 8 * sub); aux = ld2(b + 2 + 64 + 4 * sub);
                    d = (float) *(const sycl::half*)b;
                } else if constexpr (MODE == 1) {
                    const uint8_t* b = r + kb * BS;
                    const uintptr_t a = uintptr_t(b + 2 + 8 * sub);
                    const uint32_t* wa = (const uint32_t*)(a & ~uintptr_t(3));
                    if ((a & 3) == 0) { q0 = wa[0]; q1 = wa[1]; }
                    else { uint32_t w0 = wa[0], w1 = wa[1], w2 = wa[2]; q0 = (w0 >> 16) | (w1 << 16); q1 = (w1 >> 16) | (w2 << 16); }
                    const uintptr_t c = uintptr_t(b + 2 + 64 + 4 * sub);
                    const uint32_t* wc = (const uint32_t*)(c & ~uintptr_t(3));
                    if ((c & 3) == 0) aux = wc[0]; else aux = (wc[0] >> 16) | (wc[1] << 16);
                    d = (float) *(const sycl::half*)b;
                } else {
                    const sycl::uint2 qq = *(const sycl::uint2*)(r + kb * 64 + 8 * sub);
                    q0 = qq.x(); q1 = qq.y();
                    aux = *(const uint32_t*)(r + 512 + kb * 32 + 4 * sub);
                    d = (float) *(const sycl::half*)(r + 768 + 2 * kb);
                }
                uint8_t i3[8]; std::memcpy(i3, &q0, 4); std::memcpy(i3 + 4, &q1, 4);
                int wv[8];
                for (int l = 0; l < 8; l += 2) {
                    const uint32_t s = ksign((aux >> (7 * l / 2)) & 127);
                    if constexpr (MODE == 4) { wv[l] = apply(i3[l] * 0x01010101u & 0x3f3f3f3f, s & 15); wv[l + 1] = apply(i3[l + 1] * 0x01010101u & 0x3f3f3f3f, s >> 4); }
                    else { wv[l] = apply(G[i3[l]], s & 15); wv[l + 1] = apply(G[i3[l + 1]], s >> 4); }
                }
                const int a = int(aux >> 28);
                for (int e = 0; e < E; ++e) {
                    const q8& xb = x[(size_t)e * NB * 8 + kb * 8 + sub];
                    int s0 = 0;
                    for (int j = 0; j < 8; ++j) s0 = dp4a(wv[j], ((const int*)xb.qs)[j], s0);
                    acc[e] += d * (float)xb.d * (float)((a * s0 + s0 / 2) / 2);
                }
            }
            for (int e = 0; e < E; ++e) {
                float v = acc[e];
                for (int o = 4; o; o >>= 1) v += sycl::permute_group_by_xor(it.get_sub_group(), v, o);
                if (sub == 0) out[(size_t)e * rows + row] = v;
            }
            }
          });
        });
    };
    k().wait(); k().wait();
    auto t0 = std::chrono::steady_clock::now();
    for (int i = 0; i < iters; ++i) k();
    q.wait();
    ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count() / iters;
    gbs = (double)rows * ROWB / (ms * 1e6);
}

int main(int argc, char** argv) {
    const int rows = argc > 1 ? atoi(argv[1]) : 600000;   // ~470 MB of weights (far past the caches)
    sycl::queue q{sycl::gpu_selector_v};
    std::printf("device: %s, rows %d (%.0f MB)\n", q.get_device().get_info<sycl::info::device::name>().c_str(),
                rows, rows * (double)ROWB / 1e6);
    std::mt19937 rng(1);
    std::vector<uint8_t> h((size_t)rows * ROWB), p(h.size());
    for (auto& b : h) b = rng();
    for (size_t r = 0; r < (size_t)rows; ++r)          // set sane fp16 scales, then build the planar copy
        for (int kb = 0; kb < NB; ++kb) {
            uint8_t* b = &h[r * ROWB + kb * BS];
            sycl::half d = 0.01f * (1 + (rng() % 7)); std::memcpy(b, &d, 2);
            uint8_t* pr = &p[r * ROWB];
            std::memcpy(pr + kb * 64, b + 2, 64); std::memcpy(pr + 512 + kb * 32, b + 66, 32); std::memcpy(pr + 768 + 2 * kb, b, 2);
        }
    std::vector<q8> hx(E * NB * 8);
    for (auto& v : hx) { v.d = 0.02f; v.s = 0; for (auto& c : v.qs) c = int8_t(rng() % 255 - 127); }
    std::vector<uint32_t> hg(256); for (auto& g : hg) g = rng() & 0x7f7f7f7f;
    uint8_t* w = sycl::malloc_device<uint8_t>(h.size(), q);
    uint8_t* wp = sycl::malloc_device<uint8_t>(h.size(), q);
    q8* x = sycl::malloc_device<q8>(hx.size(), q);
    uint32_t* g = sycl::malloc_device<uint32_t>(256, q);
    float* o[5]; for (auto& v : o) v = sycl::malloc_device<float>((size_t)E * rows, q);
    q.memcpy(w, h.data(), h.size()); q.memcpy(wp, p.data(), p.size());
    q.memcpy(x, hx.data(), hx.size() * sizeof(q8)); q.memcpy(g, hg.data(), 1024); q.wait();
    const char* name[5] = {"A current, 2-byte loads   ", "D current, aligned+shift  ", "B planar repack, 8/4-byte ",
                           "E planar + SLM grid, pers.", "F planar, no grid (ceiling)"};
    if (argc > 2) PWG = atoi(argv[2]);
    for (int rep = 0; rep < 3; ++rep)
        for (int m = 0; m < 5; ++m) {
            double gbs, ms;
            if (m == 0) run<0>(q, w, x, g, o[0], rows, 10, gbs, ms);
            if (m == 1) run<1>(q, w, x, g, o[1], rows, 10, gbs, ms);
            if (m == 2) run<2>(q, wp, x, g, o[2], rows, 10, gbs, ms);
            if (m == 3) run<3>(q, wp, x, g, o[3], rows, 10, gbs, ms);
            if (m == 4) run<4>(q, wp, x, g, o[4], rows, 10, gbs, ms);
            std::printf("%s %7.2f ms  %6.1f GB/s\n", name[m], ms, gbs);
        }
    std::vector<float> r0((size_t)E * rows), r1(r0.size()), r2(r0.size()), r3(r0.size());
    q.memcpy(r0.data(), o[0], r0.size() * 4); q.memcpy(r1.data(), o[1], r0.size() * 4); q.memcpy(r2.data(), o[2], r0.size() * 4);
    q.memcpy(r3.data(), o[3], r0.size() * 4); q.wait();
    std::printf("bit-identical: D %s, B %s, E %s\n", std::memcmp(r0.data(), r1.data(), r0.size() * 4) ? "NO" : "yes",
                std::memcmp(r0.data(), r2.data(), r0.size() * 4) ? "NO" : "yes", std::memcmp(r0.data(), r3.data(), r0.size() * 4) ? "NO" : "yes");
    // plain streaming read for reference
    {
        const size_t n = h.size() / 16; auto* v = (const sycl::uint4*)w; uint32_t* s = (uint32_t*)o[0];
        auto k = [&] { return q.parallel_for(sycl::range<1>(n / 4), [=](sycl::id<1> i) {
            uint32_t a = 0; for (int j = 0; j < 4; ++j) { auto t = v[i * 4 + j]; a ^= t.x() ^ t.y() ^ t.z() ^ t.w(); }
            if (a == 0x12345678) s[0] = a; }); };
        k().wait(); auto t0 = std::chrono::steady_clock::now();
        for (int i = 0; i < 10; ++i) k(); q.wait();
        double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count() / 10;
        std::printf("reference streaming read     %7.2f ms  %6.1f GB/s\n", ms, h.size() / (ms * 1e6));
    }
    return 0;
}
