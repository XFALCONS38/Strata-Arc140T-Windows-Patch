// Host-only: which device names and PCI ids are the Arrow Lake-H Xe-LPG+ GPU (Arc 130T / 140T), the integrated Xe-LPG part with
// XMX that runs the Alchemist (SG8) kernels (include/strata/intel_gpu_names.hpp; sycl_queue.hpp intel_gpu_gen).  No GPU.
#include "strata/intel_gpu_names.hpp"

#include <cstdio>

static int fails = 0;
static void expect(const char* name, bool want) {
    const bool got = strata::intel_gpu_arl_h_xmx_name(name);
    if (got != want) {
        std::fprintf(stderr, "FAIL: \"%s\" -> %d, want %d\n", name, got, want);
        ++fails;
    }
}

int main() {
    // the Arc 140T / 130T, as Windows and Linux runtimes name it
    expect("Intel(R) Arc(TM) 140T GPU (16GB)", true);
    expect("Intel(R) Arc(TM) 130T GPU (16GB)", true);
    expect("Intel(R) Arc(TM) 140T GPU", true);
    expect("Intel(R) Arc(TM) 140T", true);
    expect("Intel(R) Graphics [0x7d51]", true);
    expect("Intel(R) Graphics [0x7dd1]", true);
    // Xe-LPG without XMX: Meteor Lake, Arrow Lake-U / -S
    expect("Intel(R) Arc(TM) Graphics", false);
    expect("Intel(R) Graphics [0x7d55]", false);
    expect("Intel(R) Graphics [0x7d41]", false);
    expect("Intel(R) Graphics [0x7d67]", false);
    // Lunar Lake (Xe2) and the discrete cards keep their own rules
    expect("Intel(R) Arc(TM) 140V GPU (16GB)", false);
    expect("Intel(R) Arc(TM) A750 Graphics", false);
    expect("Intel(R) Arc(TM) Pro B70 Graphics", false);
    expect("Intel(R) Graphics [0xe223]", false);
    // not Intel, and near misses
    expect("NVIDIA GeForce RTX 4140T", false);
    expect("Intel(R) Arc(TM) 1140T", false);
    expect("Intel(R) Arc(TM) 140TX", false);
    if (fails) return 1;
    std::printf("intel_gpu_names_test: ok\n");
    return 0;
}
