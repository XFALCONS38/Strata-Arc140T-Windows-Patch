#pragma once
// Intel GPU names and PCI ids that need no SYCL runtime to judge (so a plain C++ test can check them:
// engine/sycl/tests/intel_gpu_names_test.cpp).  sycl_queue.hpp asks the device first and falls back to these.
#include <cstdlib>
#include <cstring>
#include <string>

namespace strata {
// The marketing name or the "[0x....]" PCI id a driver prints for the Xe-LPG+ GPU of an Arrow Lake-H processor (Arc 130T /
// 140T), the one Xe-LPG part with XMX units: "Intel(R) Arc(TM) 140T GPU (16GB)" on Windows, "Intel(R) Graphics [0x7d51]" on
// a Linux runtime that names it by id.  Meteor Lake's and Arrow Lake-U/S's GPUs ("Intel(R) Arc(TM) Graphics", 0x7D55 ...)
// have no XMX and are not matched.
inline bool intel_gpu_arl_h_xmx_name(const std::string& n) {
    if (n.find("Intel") == std::string::npos) return false;
    if (const size_t b = n.find("[0x"); b != std::string::npos) {
        const unsigned long id = std::strtoul(n.c_str() + b + 1, nullptr, 16);
        if (id == 0x7D51 || id == 0x7DD1) return true;
    }
    for (const char* tag : {" 140T", " 130T"}) {
        if (const size_t p = n.find(tag); p != std::string::npos) {
            const size_t e = p + std::strlen(tag);
            if (e == n.size() || n[e] == ' ' || n[e] == '(') return true;
        }
    }
    return false;
}
}  // namespace strata
