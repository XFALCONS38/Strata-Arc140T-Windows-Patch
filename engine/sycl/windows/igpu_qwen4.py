#!/usr/bin/env python3
"""engine/sycl/windows/igpu_qwen4.py - Qwen4-35B-A3B on an Intel GPU built into the processor, on Windows (SYCL engine).

The Linux route for an integrated Arc (sycl/setup_intel.py, to_sycl_igpu, strata-sycl-native.sh) does not exist on Windows: setup stops
at built-in graphics and the Terminal offers no sycl engine there.  This tool is the Windows route for one PC:

    1. finds the Intel GPU (Win32_VideoController: PCI vendor 8086, the device id, the driver version)
    2. prepares the model from the GGUF files already on the PC (no download): the 40-block trunk view (tools/qwen4_split_gguf.py), the
       pack (tools/iq_pack.py, which also exports the tokenizer), the draft layer's runtime from blk.40 of shard 1 (tools/qwen4_mtp_rt.py
       --experts native) for the GSQ-RCO builds, and a uniform 40 x 256 expert profile (tools/make_profile.py)
    3. writes the run config (exe = the SYCL strata.exe at the q4_lite shape, the arguments of qwen4_family.gguf_engine_args, the
       iGPU memory plan of to_sycl_igpu, the engine settings of strata-sycl-native.sh) and run-<name>.bat, which starts
       terminal/serve/server.py with it.

    python engine/sycl/windows/igpu_qwen4.py --shard1 <...-00001-of-00002.gguf> --shard2 <...-00002-of-00002.gguf> \
        --exe engine/build-sycl-win/strata.exe --oneapi "C:/Program Files (x86)/Intel/oneAPI" --work <folder for the prepared files>

`--check` only reports what it finds and what it would write.  Every step is skipped when its output is already there (`--redo` redoes it).
The prepared files take about 17.5 GB for GSQ-RCO-IQ3_XXS (trunk view 15.1 GB, pack 1.8 GB, draft layer 0.5 GB): the tool stops before a
step when the drive has less room than the step writes.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
TERMINAL = REPO / "terminal"
TOOLS = TERMINAL / "tools"
sys.path.insert(0, str(TERMINAL))

#: Intel GPUs built into the processor that this route was written for, by PCI device id -> (name, XMX).  The engine picks its kernels
#: from the device itself (engine/sycl/include/strata/sycl_queue.hpp intel_gpu_gen); this table only names the GPU and warns about one
#: without XMX (Meteor Lake, Arrow Lake-U/S: the plain kernels, slower prompts).
INTEL_IGPU = {"7d51": ("Arc 140T / 130T (Arrow Lake-H, Xe-LPG+)", True), "7dd1": ("Arc 140T / 130T (Arrow Lake-H, Xe-LPG+)", True),
              "64a0": ("Arc 140V / 130V (Lunar Lake, Xe2)", True),
              "7d55": ("Arc Graphics (Meteor Lake, Xe-LPG)", False), "7dd5": ("Arc Graphics (Meteor Lake, Xe-LPG)", False),
              "7d45": ("Graphics (Meteor Lake-U)", False), "7d40": ("Graphics (Meteor Lake-U)", False),
              "7d41": ("Graphics (Arrow Lake-U)", False), "7d67": ("Graphics (Arrow Lake-S)", False)}

#: The engine settings of strata-sycl-native.sh (the Linux launcher for integrated Arc GPUs), for the run config's "env".  The server
#: sets ONEAPI_DEVICE_SELECTOR=level_zero:gpu itself for a sycl config.  SYCL_CACHE_PERSISTENT=1: the JIT build compiles each kernel at
#: its first use; the persistent cache keeps that for the next start (the Arc 140T entry of setup_intel.to_sycl_igpu sets it too).
#: STRATA_ONE_TOKEN_COMMIT=0: a one-token window's GDN recurrence leaves the state to the commit kernel instead of storing it
#: itself.  Measured on an Arc 140T (Windows, Qwen4-35B-A3B UD-IQ3_XXS, every expert resident): the self-committing variant
#: took 46 ms of a 125 ms token (30 layers), the split one 3.6 ms; 7.9 -> 11.3 tok/s, the same text at temperature 0.
#: STRATA_GDN_SG16=0: the 16-lane GDN kernel is opt-in (not bitwise, no faster).
IGPU_ENV = {"SYCL_CACHE_PERSISTENT": "1", "UR_L0_ENABLE_RELAXED_ALLOCATION_LIMITS": "1", "STRATA_VERIFY_DEVICE_PLAN": "1",
            "STRATA_VERIFY_NO_HOST": "1", "STRATA_STAGER_THREADS": "8", "STRATA_NO_MULTI_GR": "1",
            "STRATA_ONE_TOKEN_COMMIT": "0", "STRATA_GDN_SG16": "0"}

#: what each preparation step writes (GB), for the room check: GSQ-RCO-IQ3_XXS's measured sizes (qwen4_family.GGUF_QUANTS); the trunk
#: view of another file is about the size of its shard 1.
STEP_GB = {"trunk": None, "pack": 1.8, "mtp": 0.6}


def pci_id(pnp: str) -> tuple[str, str]:
    """("8086", "7d51") from a PNPDeviceID such as PCI\\VEN_8086&DEV_7D51&SUBSYS_1FD31043&REV_03\\3&11583659&0&10; ("", "") when it is not PCI."""
    m = re.search(r"VEN_([0-9A-Fa-f]{4})&DEV_([0-9A-Fa-f]{4})", str(pnp or ""))
    return (m.group(1).lower(), m.group(2).lower()) if m else ("", "")


def intel_gpus(controllers: list[dict]) -> list[dict]:
    """The Intel GPUs among Win32_VideoController rows ({"Name", "PNPDeviceID", "DriverVersion"}), integrated or not, with the device id
    and what this route knows about it."""
    out = []
    for c in controllers or []:
        vendor, dev = pci_id(c.get("PNPDeviceID"))
        if vendor != "8086":
            continue
        known = INTEL_IGPU.get(dev)
        out.append({"name": c.get("Name") or f"Intel GPU {dev}", "devid": dev, "driver": c.get("DriverVersion") or "",
                    "integrated": known is not None, "xmx": bool(known and known[1]), "family": known[0] if known else ""})
    return out


def video_controllers() -> list[dict]:
    """Win32_VideoController through PowerShell (no WMI module needed in Python)."""
    ps = "Get-CimInstance Win32_VideoController | Select-Object Name,PNPDeviceID,DriverVersion | ConvertTo-Json -Compress"
    r = subprocess.run(["powershell", "-NoProfile", "-Command", ps], capture_output=True, text=True, timeout=60)
    text = (r.stdout or "").strip()
    if not text:
        return []
    data = json.loads(text)
    return data if isinstance(data, list) else [data]


def is_gsq(shard1: Path) -> bool:
    """ISTA-DASLab's GSQ-RCO files carry their own draft layer (blk.40 of shard 1)."""
    return "gsq-rco" in shard1.name.lower()


def model_key(shard1: Path) -> str:
    """The model_name of the run config: qwen4-35b-a3b-<build> from the file name (qwen4-35b-a3b-gsq-rco-iq3_xxs), else qwen4-35b-a3b-gguf."""
    m = re.match(r"Qwen4-35B-A3B-(.+?)-0000\d-of-0000\d\.gguf$", shard1.name, re.I)
    return "qwen4-35b-a3b-" + (m.group(1).lower() if m else "gguf")


def paths(work: Path) -> dict:
    return {"trunk": work / "trunk40.gguf", "pack": work / "pack", "mtp": work / "mtp-rt-blk40", "profile": work / "expert-profile-uniform.bin"}


def oneapi_lib_dirs(oneapi: Path | None) -> list[str]:
    """The folders strata.exe of a development build loads its DLLs from (sycl*.dll, the Unified Runtime adapters, TCM).  A packaged engine
    carries them beside the exe and needs none."""
    if not oneapi:
        return []
    return [str(d) for d in (oneapi / "compiler" / "latest" / "bin", oneapi / "tcm" / "latest" / "bin") if d.is_dir()]


def drop_flag(args: list[str], flag: str, takes_value: bool = True) -> None:
    """Every `flag` (and its value) out of `args`, in place."""
    i = 0
    while i < len(args):
        if args[i] == flag:
            del args[i:i + (2 if takes_value else 1)]
            continue
        i += 1


def set_flag(args: list[str], flag: str, value: str | None = None) -> None:
    """`flag` once, with `value` (a bare switch when None): a value qwen4_family already wrote is replaced, never doubled."""
    drop_flag(args, flag, value is not None)
    args += [flag] if value is None else [flag, value]


def engine_args(p: dict, shard2: Path, *, mtp: bool, ctx: int, kv: str, reserve_mib: int) -> list[str]:
    """qwen4_family.gguf_engine_args for this PC (backend sycl, a shared-memory GPU), then the iGPU memory plan of
    setup_intel.to_sycl_igpu: the experts streamed from the file into one automatic cache sized from the RAM, no KV streaming."""
    from strata_control import qwen4_family as F
    args = F.gguf_engine_args(p["trunk"], shard2, pack=p["pack"], profile=p["profile"], mtp_rt=p["mtp"] if mtp else None,
                              ctx=ctx, kv=kv, unified=True, backend="sycl")
    drop_flag(args, "--kv-resident")                       # the iGPU plan keeps the KV in the one pool: never KV streaming
    set_flag(args, "--expert-cache", "auto")
    set_flag(args, "--stream-experts")
    set_flag(args, "--vram-reserve-mib", str(reserve_mib))
    return args


def run_config(exe: Path, shard1: Path, shard2: Path, work: Path, *, oneapi: Path | None, port: int, mtp: bool, ctx: int = 32768,
               kv: str = "int8", reserve_mib: int | None = None, env: dict | None = None) -> dict:
    p = paths(work)
    reserve = reserve_mib if reserve_mib is not None else (1024 if ctx <= 32768 else 2048)
    cfg = {"exe": str(exe), "backend": "sycl", "arch": "qwen4exp_q4_lite", "model_name": model_key(shard1),
           "tokenizer": str(p["pack"] / "tokenizer"), "args": engine_args(p, shard2, mtp=mtp, ctx=ctx, kv=kv, reserve_mib=reserve),
           "env": {**IGPU_ENV, **(env or {})}, "host": "127.0.0.1", "port": port, "open_browser": False,
           "log": str(work / "engine.log"), "source": "engine/sycl/windows/igpu_qwen4.py"}
    dirs = oneapi_lib_dirs(oneapi)
    if dirs:
        cfg["lib_dirs"] = dirs
    return cfg


def run_script(cfg_path: Path, port: int, python: str = sys.executable) -> bytes:
    """run-<name>.bat: the server with this config (as setup.write_run_script writes it, CRLF)."""
    serve = [python, str(TERMINAL / "serve" / "server.py"), "--engine", "strata", "--config", str(cfg_path), "--port", str(port)]
    return ("@echo off\r\ntitle Strata (Intel iGPU)\r\ncd /d \"" + str(TERMINAL) + "\"\r\n" + " ".join(f'"{x}"' for x in serve) +
            "\r\nif errorlevel 1 pause\r\n").encode("utf-8")


def free_gb(folder: Path) -> float:
    folder.mkdir(parents=True, exist_ok=True)
    return shutil.disk_usage(folder).free / 1e9


def steps(shard1: Path, work: Path, mtp: bool) -> list[tuple[str, Path, list[str], float]]:
    """(name, output, command, GB it writes) for each preparation step, in order."""
    p = paths(work)
    py = sys.executable
    out = [("trunk", p["trunk"], [py, str(TOOLS / "qwen4_split_gguf.py"), "--gguf", str(shard1), "--out", str(p["trunk"])],
            shard1.stat().st_size / 1e9 if shard1.exists() else 16.0),
           ("pack", p["pack"], [py, str(TOOLS / "iq_pack.py"), "--gguf", str(p["trunk"]), "--out", str(p["pack"]), "--compat-bf16"], STEP_GB["pack"])]
    if mtp:
        out.append(("mtp", p["mtp"], [py, str(TOOLS / "qwen4_mtp_rt.py"), "--gguf", str(shard1), "--out", str(p["mtp"]), "--experts", "native"],
                    STEP_GB["mtp"]))
    out.append(("profile", p["profile"], [py, str(TOOLS / "make_profile.py"), "--no-base", "--n-layer", "40", "--n-expert", "256",
                                          "--out", str(p["profile"])], 0.01))
    return out


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--shard1", type=Path, required=True, help="the model's shard 1 (...-00001-of-00002.gguf)")
    ap.add_argument("--shard2", type=Path, required=True, help="shard 2: the PLE table (...-00002-of-00002.gguf)")
    ap.add_argument("--exe", type=Path, required=True, help="the SYCL strata.exe built at the q4_lite shape")
    ap.add_argument("--work", type=Path, required=True, help="where the prepared files, the run config and the run script go")
    ap.add_argument("--oneapi", type=Path, default=None, help="the oneAPI folder of a development build (its DLLs go on the engine's PATH)")
    ap.add_argument("--port", type=int, default=8085)
    ap.add_argument("--context", type=int, default=32768)
    ap.add_argument("--kv", default="int8")
    ap.add_argument("--mtp", choices=("auto", "on", "off"), default="auto", help="the draft layer: auto = on for the GSQ-RCO files (it is in shard 1)")
    ap.add_argument("--check", action="store_true", help="report and write nothing")
    ap.add_argument("--redo", action="store_true", help="redo the preparation steps whose output exists")
    a = ap.parse_args(argv)

    if os.name == "nt":
        gpus = intel_gpus(video_controllers())
        for g in gpus:
            kind = ("built into the processor, " + g["family"]) if g["integrated"] else "not in this route's table"
            print(f"GPU: {g['name']} (8086:{g['devid']}, driver {g['driver']}): {kind}")
            if g["integrated"] and not g["xmx"]:
                print("     no XMX units: the engine runs its plain kernels (prompts are slower)")
        if not any(g["integrated"] for g in gpus):
            print("no Intel GPU built into the processor was found: this route is for one (an Arc card has its own route, docs/INTEL_ARC.md)")
    for f in (a.shard1, a.shard2):
        if not f.is_file():
            print(f"missing: {f}", file=sys.stderr)
            return 1
    mtp = a.mtp == "on" or (a.mtp == "auto" and is_gsq(a.shard1))
    work = a.work.resolve()
    print(f"model: {model_key(a.shard1)}; draft layer {'on (blk.40 of shard 1)' if mtp else 'off'}; prepared files in {work}")
    for name, out, cmd, gb in steps(a.shard1, work, mtp):
        if out.exists() and not a.redo:
            print(f"  {name}: done ({out.name})")
            continue
        room = free_gb(work)
        print(f"  {name}: writes about {gb:.1f} GB, {room:.1f} GB free" + ("" if not a.check else " (--check: not run)"))
        if a.check:
            continue
        if room < gb + 1.0:
            print(f"not enough room on the drive for the {name} step: free about {gb + 1.0 - room:.1f} GB more, then run this again", file=sys.stderr)
            return 2
        print("+", subprocess.list2cmdline(cmd), flush=True)
        subprocess.run(cmd, check=True, cwd=str(TERMINAL))
    cfg = run_config(a.exe.resolve(), a.shard1.resolve(), a.shard2.resolve(), work, oneapi=a.oneapi, port=a.port, mtp=mtp, ctx=a.context, kv=a.kv)
    cfg_path = work / f"strata-{cfg['model_name']}-igpu.json"
    bat = work / f"run-{cfg['model_name']}-igpu.bat"
    if a.check:
        print(json.dumps(cfg, indent=1))
        return 0
    if not a.exe.is_file():
        print(f"note: {a.exe} does not exist yet; the config names it anyway", file=sys.stderr)
    cfg_path.write_text(json.dumps(cfg, indent=1), encoding="utf-8")
    bat.write_bytes(run_script(cfg_path, a.port))
    print(f"run config: {cfg_path}\nstart it:   {bat}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
