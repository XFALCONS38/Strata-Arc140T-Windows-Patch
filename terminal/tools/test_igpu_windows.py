"""The Windows route for an Intel GPU built into the processor (the Arc 140T of an Arrow Lake-H laptop): engine/sycl/windows/igpu_qwen4.py,
the JIT / arl-h words of tools/packaging/build_sycl_windows.py, and the arl-h branch of engine/sycl/CMakeLists.txt (SG8-only XMX).

    python -m unittest tools.test_igpu_windows -v

No GPU, no oneAPI, no model: fake Win32_VideoController rows, fake shard files, and CMake (skipped without it) evaluating the
CMakeLists lines that map an AOT device list to the XMX defines.
"""
from __future__ import annotations

import importlib.util
import json
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REPO = ROOT.parent
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(REPO / "tools" / "packaging"))


def load(path: Path, name: str):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


IG = load(REPO / "engine" / "sycl" / "windows" / "igpu_qwen4.py", "igpu_qwen4_test")
import build_sycl_windows as B  # noqa: E402

ROW_140T = {"Name": "Intel(R) Arc(TM) 140T GPU (16GB)", "PNPDeviceID": r"PCI\VEN_8086&DEV_7D51&SUBSYS_1FD31043&REV_03\3&11583659&0&10",
            "DriverVersion": "32.0.101.8860"}


class Detect(unittest.TestCase):
    def test_pci_id(self):
        self.assertEqual(IG.pci_id(ROW_140T["PNPDeviceID"]), ("8086", "7d51"))
        self.assertEqual(IG.pci_id("ROOT\\BasicDisplay\\0000"), ("", ""))
        self.assertEqual(IG.pci_id(None), ("", ""))

    def test_the_140t_is_integrated_with_xmx(self):
        (g,) = IG.intel_gpus([ROW_140T])
        self.assertEqual((g["devid"], g["integrated"], g["xmx"], g["driver"]), ("7d51", True, True, "32.0.101.8860"))
        self.assertIn("Arrow Lake-H", g["family"])

    def test_meteor_lake_is_integrated_without_xmx(self):
        (g,) = IG.intel_gpus([{"Name": "Intel(R) Arc(TM) Graphics", "PNPDeviceID": r"PCI\VEN_8086&DEV_7D55&SUBSYS_0"}])
        self.assertEqual((g["integrated"], g["xmx"]), (True, False))

    def test_other_vendors_and_unknown_intel(self):
        rows = [{"Name": "NVIDIA GeForce RTX 4060", "PNPDeviceID": r"PCI\VEN_10DE&DEV_28E0&SUBSYS_0"},
                {"Name": "Intel(R) Arc(TM) A750 Graphics", "PNPDeviceID": r"PCI\VEN_8086&DEV_56A1&SUBSYS_0"}]
        (g,) = IG.intel_gpus(rows)
        self.assertEqual((g["devid"], g["integrated"]), ("56a1", False))


class Config(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.s1 = self.tmp / "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf"
        self.s2 = self.tmp / "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00002-of-00002.gguf"
        self.s1.write_bytes(b"GGUF")
        self.s2.write_bytes(b"GGUF")
        self.work = self.tmp / "work"
        self.oneapi = self.tmp / "oneAPI"
        (self.oneapi / "compiler" / "latest" / "bin").mkdir(parents=True)

    def cfg(self, **kw):
        return IG.run_config(self.tmp / "strata.exe", self.s1, self.s2, self.work, oneapi=self.oneapi, port=8085,
                             mtp=kw.pop("mtp", True), **kw)

    def arg(self, args, flag):
        return args[args.index(flag) + 1]

    def test_model_name_and_gsq(self):
        self.assertEqual(IG.model_key(self.s1), "qwen4-35b-a3b-gsq-rco-iq3_xxs")
        self.assertTrue(IG.is_gsq(self.s1))
        self.assertEqual(IG.model_key(Path("other.gguf")), "qwen4-35b-a3b-gguf")
        self.assertFalse(IG.is_gsq(Path("Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf")))

    def test_the_server_reads_it_as_qwen4_on_sycl(self):
        from serve import qwen4_kind
        c = self.cfg()
        self.assertTrue(qwen4_kind.is_qwen4(c))
        self.assertEqual((c["backend"], c["arch"]), ("sycl", "qwen4exp_q4_lite"))
        self.assertEqual(c["tokenizer"], str(self.work / "pack" / "tokenizer"))

    def test_engine_files_and_igpu_memory_plan(self):
        a = self.cfg()["args"]
        trunk = str(self.work / "trunk40.gguf")
        self.assertEqual(self.arg(a, "--native"), trunk)
        self.assertEqual(self.arg(a, "--native-dense-gguf"), trunk, "the trunk view, or the PLE tensors are read twice")
        self.assertEqual(self.arg(a, "--ple-gguf"), str(self.s2))
        self.assertEqual(self.arg(a, "--pack"), str(self.work / "pack"))
        self.assertEqual(self.arg(a, "--mtp"), str(self.work / "mtp-rt-blk40"))
        self.assertEqual(self.arg(a, "--expert-cache"), "auto")
        self.assertIn("--stream-experts", a)
        self.assertEqual(self.arg(a, "--vram-reserve-mib"), "1024")
        self.assertEqual(self.arg(a, "--max-context"), "32768")
        self.assertNotIn("--kv-resident", a, "one pool of memory: no KV streaming")
        for flag in ("--vram-reserve-mib", "--expert-cache", "--stream-experts", "--native", "--max-context"):
            self.assertEqual(a.count(flag), 1, f"{flag} once, never doubled")

    def test_long_context_reserve_and_no_kv_streaming(self):
        a = self.cfg(ctx=131072)["args"]
        self.assertEqual(self.arg(a, "--vram-reserve-mib"), "2048")
        self.assertNotIn("--kv-resident", a)

    def test_mtp_off(self):
        a = self.cfg(mtp=False)["args"]
        self.assertNotIn("--mtp", a)

    def test_env_and_lib_dirs(self):
        c = self.cfg(env={"STRATA_STAGER_THREADS": "12"})
        self.assertEqual(c["env"]["UR_L0_ENABLE_RELAXED_ALLOCATION_LIMITS"], "1")
        self.assertEqual(c["env"]["SYCL_CACHE_PERSISTENT"], "1")
        self.assertEqual(c["env"]["STRATA_VERIFY_NO_HOST"], "1")
        self.assertEqual(c["env"]["STRATA_ONE_TOKEN_COMMIT"], "0")   # the 140T's slow self-committing GDN step
        self.assertEqual(c["env"]["STRATA_GDN_SG16"], "0")
        self.assertEqual(c["env"]["STRATA_STAGER_THREADS"], "12", "a setting given wins")
        self.assertEqual(c["lib_dirs"], [str(self.oneapi / "compiler" / "latest" / "bin")])
        c2 = IG.run_config(self.tmp / "strata.exe", self.s1, self.s2, self.work, oneapi=None, port=8085, mtp=True)
        self.assertNotIn("lib_dirs", c2, "a packaged engine carries its DLLs")

    def test_json_round_trip(self):
        c = self.cfg()
        self.assertEqual(json.loads(json.dumps(c)), c)

    def test_run_script_is_crlf_and_starts_the_server(self):
        bat = IG.run_script(self.work / "cfg.json", 8085, python="C:/Python314/python.exe").decode("utf-8")
        self.assertTrue(bat.startswith("@echo off\r\n"))
        self.assertNotIn("\r\r\n", bat)
        self.assertIn("server.py", bat)
        self.assertIn('"--config" "' + str(self.work / "cfg.json") + '"', bat)
        self.assertIn('"--port" "8085"', bat)

    def test_steps_in_order_and_mtp_only_when_on(self):
        names = [s[0] for s in IG.steps(self.s1, self.work, True)]
        self.assertEqual(names, ["trunk", "pack", "mtp", "profile"])
        self.assertEqual([s[0] for s in IG.steps(self.s1, self.work, False)], ["trunk", "pack", "profile"])
        for name, out, cmd, gb in IG.steps(self.s1, self.work, True):
            self.assertTrue(Path(cmd[1]).is_file(), f"{name}: {cmd[1]} is not in the tree")
        prof = IG.steps(self.s1, self.work, False)[-1][2]
        self.assertEqual(prof[prof.index("--n-layer") + 1], "40")
        self.assertEqual(prof[prof.index("--n-expert") + 1], "256")

    def test_check_writes_nothing(self):
        rc = IG.main(["--shard1", str(self.s1), "--shard2", str(self.s2), "--exe", str(self.tmp / "strata.exe"),
                      "--work", str(self.work), "--check"])
        self.assertEqual(rc, 0)
        self.assertFalse(any(self.work.glob("*.json")))
        self.assertFalse(any(self.work.glob("*.bat")))


class BuildScript(unittest.TestCase):
    def test_jit_words(self):
        for w in ("jit", "JIT", "spir64", "none", ""):
            self.assertEqual(B.aot_device_list(w), "", w)
            self.assertEqual(B.package_archs(w), ["spir64"], w)

    def test_aot_lists_pass_through(self):
        self.assertEqual(B.aot_device_list("arl-h"), "arl-h")
        self.assertEqual(B.package_archs("arl-h"), ["arl-h"])
        self.assertEqual(B.package_archs("bmg-g21,bmg-g31"), ["bmg-g21", "bmg-g31"])

    def test_configure_flags(self):
        self.assertIn("-DSTRATA_SYCL_AOT=", B.configure_flags("jit", [], False))
        self.assertIn("-DSTRATA_SYCL_AOT=arl-h", B.configure_flags("arl-h", [], False))
        self.assertIn("-DSTRATA_SYCL_AOT=bmg-g31", B.configure_flags("bmg-g31", [], False), "the release default is unchanged")


@unittest.skipUnless(shutil.which("cmake"), "cmake is not on PATH")
class CMakeXmxDefines(unittest.TestCase):
    """The lines of engine/sycl/CMakeLists.txt from `set(_sycl_aot_devs ...)` to the XMX defines, run by CMake in script mode with
    add_compile_definitions recorded: which define an AOT device list gets."""

    @classmethod
    def setUpClass(cls):
        text = (REPO / "engine" / "sycl" / "CMakeLists.txt").read_text(encoding="utf-8")
        start = text.index('set(_sycl_aot_devs "${STRATA_SYCL_AOT}")')
        end = text.index("endif()", text.index('add_compile_definitions(STRATA_NO_DG2_XMX=1)')) + len("endif()")
        cls.block = text[start:end]

    def defines(self, aot: str) -> list[str]:
        with tempfile.TemporaryDirectory() as td:
            script = Path(td) / "probe.cmake"
            script.write_text("set(_defs \"\")\nmacro(add_compile_definitions)\n  list(APPEND _defs ${ARGN})\nendmacro()\n"
                              f'set(STRATA_SYCL_AOT "{aot}")\n' + self.block + '\nmessage(STATUS "DEFS=${_defs}")\n', encoding="utf-8")
            r = subprocess.run(["cmake", "-P", str(script)], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stderr)
            m = re.search(r"DEFS=(.*)", r.stdout + r.stderr)
            return [d for d in (m.group(1).strip().split(";") if m else []) if d]

    def test_arl_h_is_sg8_only(self):
        self.assertEqual(self.defines("arl-h"), ["STRATA_XMX_SG8_ONLY=1"])

    def test_the_other_targets_are_unchanged(self):
        self.assertEqual(self.defines("bmg-g31"), ["STRATA_XMX_SG16=1"])
        self.assertEqual(self.defines("acm-g10"), ["STRATA_XMX_SG8_ONLY=1"])
        self.assertEqual(self.defines(""), [], "JIT: both sub-group sizes, picked at run time")
        self.assertEqual(self.defines("arl-h,spir64"), [], "AOT + SPIR-V: both")
        self.assertEqual(self.defines("arl-h,bmg-g31"), [], "a mixed list keeps both")


if __name__ == "__main__":
    unittest.main()
