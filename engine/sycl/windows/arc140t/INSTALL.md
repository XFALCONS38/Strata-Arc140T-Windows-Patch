# Install and run: Qwen4-35B-A3B on an Intel Arc 140T laptop with Strata (Windows)

Step by step, from an empty laptop to a running model. **This works for one model only: Qwen4-35B-A3B, UD-IQ3_XXS** (step 6);
other models are not supported by this patch. This is an unofficial patch on top of
[Strata](https://github.com/Niko1221/Strata); see [README.md](README.md) for what it changes and what was measured.

> **Tested:** this guide was followed step by step on the test laptop (Intel driver 32.0.101.9150), in fresh folders from step 3
> on. The model downloads in step 6 were checked by link (both resolve to the listed sizes) instead of being downloaded again;
> the files already on the laptop match the listed SHA-256. Step 9 (the DFlash2 drafter, added with release r3) was run into an
> empty folder: it downloaded the drafter (resuming once after the connection dropped) and wrote a pack byte-identical to the one
> r3 was measured with.

## What you need

| | |
| --- | --- |
| Laptop | Intel Core Ultra 200H with **Arc 140T** (or Arc 130T) graphics. In Task Manager > Performance, the GPU is called "Intel(R) Arc(TM) 140T GPU". |
| Memory | **32 GB** of RAM. 16 GB is not enough: the model alone is about 17 GB. |
| System | Windows 11, 64-bit. |
| Disk | About **52 GB** free: 28.7 GB of model downloads, 17.5 GB of prepared files, about 1.2 GB for the drafter (step 9), the rest for the tools. |
| Model | Only Qwen4-35B-A3B UD-IQ3_XXS, the two files in step 6. |
| Internet | Only for the downloads in steps 2 to 9. Running the model needs none. |

## 1. Graphics driver and the GPU memory setting

1. Install the newest Intel graphics driver for Arc and Iris Xe graphics (Intel Driver & Support Assistant, or intel.com).
   Intel Graphics Software comes with it.
2. In **Intel Graphics Software**, set **Shared GPU Memory Override** to **about 24 GB**. The slider shows a percentage: on a
   32 GB laptop, 24 GB is the **77%** position.
3. **Restart** the laptop.

Windows otherwise lets the GPU use only about half of the RAM (16 GB), and the model does not fit. **Check this setting after
every driver update:** an update can put it back to the default.

## 2. Python and Git

- **Python** 3.12 or newer from [python.org](https://www.python.org/downloads/windows/). In the installer, tick
  **"Add python.exe to PATH"**. (Tested with 3.14.)
- **Git** for Windows from [git-scm.com](https://git-scm.com/download/win), default options.

## 3. Get the code

Open **PowerShell** and run, with this repository's address from the green **Code** button on its GitHub page:

```powershell
git clone --branch arc-140t <this repository's address> C:\Strata
```

Use a folder without spaces in its name; `C:\Strata` is what the rest of this guide assumes. (Instead of `git clone`, you can
download the branch as a ZIP from the same **Code** button and extract it to `C:\Strata`.)

## 4. Python packages

```powershell
cd C:\Strata
python -m venv .venv
.venv\Scripts\python -m pip install -r terminal\requirements.txt
```

This puts Strata's Python packages into `C:\Strata\.venv`, which is where the launcher looks for them.

## 5. The engine (ready-made)

1. On this repository's GitHub page, open **Releases** and download `strata-engine-arc140t-windows-x86_64-sycl.zip`
   from the release marked **Latest** (about 33 MB). The release page lists its SHA-256; check it with `Get-FileHash <file>`.
   Each release goes with the launcher and server of its own commit, named on its release page; the branch's newest commit
   goes with the Latest release.
2. Extract it into the engine folder:

   ```powershell
   Expand-Archive $HOME\Downloads\strata-engine-arc140t-windows-x86_64-sycl.zip -DestinationPath C:\Strata\engine\build-sycl-win
   ```

   Afterwards `strata.exe` must be at `C:\Strata\engine\build-sycl-win\strata.exe`, with the DLLs and the `licenses` folder
   next to it. The package carries the Intel runtime it needs; you do not need Intel oneAPI to run it.

To build the engine yourself instead, see [Build the engine from source](#build-the-engine-from-source) at the end.

## 6. Download the model

Only one model, in one quantization: **Qwen4-35B-A3B UD-IQ3_XXS** by Unsloth, two files. Put them in a folder of their own,
for example `C:\Strata-models`:

```powershell
mkdir C:\Strata-models
cd C:\Strata-models
$base = "https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/85a51187d937d87d799be9a10fa30732ee31432c/UD-IQ3_XXS"
curl.exe -L -C - --retry 20 -o Qwen4-35B-A3B-UD-IQ3_XXS-00001-of-00002.gguf "$base/Qwen4-35B-A3B-UD-IQ3_XXS-00001-of-00002.gguf"
curl.exe -L -C - --retry 20 -o Qwen4-35B-A3B-UD-IQ3_XXS-00002-of-00002.gguf "$base/Qwen4-35B-A3B-UD-IQ3_XXS-00002-of-00002.gguf"
```

| File | Size | SHA-256 |
| --- | --- | --- |
| `Qwen4-35B-A3B-UD-IQ3_XXS-00001-of-00002.gguf` (the model) | 17,214,963,808 bytes | `5dd9d1b30830d9573649aa1d2d2e5a6533e2f6c8eba27bd6e042c6a2adb50ecb` |
| `Qwen4-35B-A3B-UD-IQ3_XXS-00002-of-00002.gguf` (the PLE table) | 11,520,258,240 bytes | `419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4` |

The links point to a fixed revision of the repository, so the files are the ones this patch was tested with. `-C -` resumes an
interrupted download. To check a file: `Get-FileHash <file>` (the hash must match the table).

## 7. Prepare the model

```powershell
cd C:\Strata
.venv\Scripts\python engine\sycl\windows\igpu_qwen4.py `
  --shard1 C:\Strata-models\Qwen4-35B-A3B-UD-IQ3_XXS-00001-of-00002.gguf `
  --shard2 C:\Strata-models\Qwen4-35B-A3B-UD-IQ3_XXS-00002-of-00002.gguf `
  --exe C:\Strata\engine\build-sycl-win\strata.exe `
  --work C:\Strata-work --mtp on
```

It reads the two files (nothing is downloaded) and writes about 17.5 GB to `C:\Strata-work`: a view of the model the engine
reads, its pack and tokenizer, the draft layer (`--mtp on`; it makes answers faster and does not change them), an expert
profile, and the **run config** `strata-qwen4-35b-a3b-ud-iq3_xxs-igpu.json`.
On the test laptop this took about 2 minutes. It is done once; later starts use the prepared files.

After this step the model file `...-00001-of-00002.gguf` (17.2 GB) is no longer used: you can delete it if you need the space.
Keep `...-00002-of-00002.gguf`, which the model reads every time. You need file 1 again only to prepare once more.

## 8. Point the launcher at the run config

Open `C:\Strata\engine\sycl\windows\arc140t\launcher\settings.ini` in Notepad and set:

```ini
run_config = C:\Strata-work\strata-qwen4-35b-a3b-ud-iq3_xxs-igpu.json
```

Everything else in `settings.ini` has working defaults and is explained in the file.

## 9. The DFlash2 drafter (once)

The launcher drafts with DFlash2 (`dflash2 = on` in `settings.ini`): a small separate model proposes up to 8 tokens and the
main model checks them all at once. It makes long answers faster and never changes them. Get it once:

Double-click `C:\Strata\engine\sycl\windows\arc140t\launcher\Make-DFlash2-Pack.bat`.

It downloads the drafter [RadixArk/Qwen4-35B-A3B-Dflash2](https://huggingface.co/RadixArk/Qwen4-35B-A3B-Dflash2)
(Apache-2.0, a fixed revision, about 0.8 GB, checked by SHA-256), packs it in a few minutes, and writes
`dflash2\qwen4-35b-a3b-dflash2.q4_0.pack` (about 0.4 GB) next to the run config from step 8, where the launcher looks for it.
Afterwards you can delete the `dflash2\src` folder it downloaded into.

To skip this step and draft with the MTP layer from step 7 instead, set `dflash2 = off` and `vram_reserve_mib = 768` in
`settings.ini`.

## 10. Run

Double-click `C:\Strata\engine\sycl\windows\arc140t\launcher\Start-Strata.bat`.

- A window opens and loads the model; on the test laptop it was ready after about 35 seconds. The very first start can take
  longer while the GPU code is compiled. The laptop can be slow while the model loads.
- When it says the server is ready, open **http://127.0.0.1:8095/** in your browser and chat.
- Other programs can use it as an OpenAI-compatible server at `http://127.0.0.1:8095/v1`.
- **Close the window to stop the model** and free the memory.

The server answers only on this laptop. Read [Security and privacy](README.md#security-and-privacy) before changing that or
turning on `stock_pot`.

## When something goes wrong

| Message or symptom | What to do |
| --- | --- |
| `REFUSED: this model does not fit ... experts ... have no room` | The GPU memory setting is too low or was reset by a driver update: step 1. Close large programs (a browser with many tabs can hold several GB). |
| `port 8095 is already in use` | Another Strata server is running: close it, or set another `port` in `settings.ini`. |
| `the engine is missing` / `Python is missing` | Steps 4 and 5: check the paths `C:\Strata\.venv\Scripts\python.exe` and `C:\Strata\engine\build-sycl-win\strata.exe`. |
| `run_config ... must point to the run config` | Step 8. |
| `dflash2 = on, but the drafter pack is missing` | Step 9, or set `dflash2 = off` (and `vram_reserve_mib = 768`) in `settings.ini`. |
| Very slow first answers | The first start compiles the GPU code; later starts reuse it. |

## Remove it

Delete `C:\Strata`, `C:\Strata-work` and `C:\Strata-models`. Nothing else is installed apart from Python, Git and the driver,
which you can keep or uninstall from Windows Settings. Set the GPU memory setting back if you want.

## Build the engine from source

Instead of step 5, if you want to build `strata.exe` yourself:

1. Install **Visual Studio 2022 Build Tools** with the workload **Desktop development with C++** (it includes the Windows SDK).
2. Install the **Intel oneAPI DPC++/C++ Compiler** 2026.1 or newer.
3. Install CMake and Ninja into the Python environment: `.venv\Scripts\python -m pip install -r terminal\requirements-build.txt`.
4. In PowerShell (adjust the two paths if you installed elsewhere):

   ```powershell
   cd C:\Strata
   $env:SHAPE = "q4_lite"
   $env:PATH = "C:\Strata\.venv\Scripts;" + $env:PATH
   .venv\Scripts\python tools\packaging\build_sycl_windows.py `
     --oneapi "C:\Program Files (x86)\Intel\oneAPI" `
     --vcvars "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" `
     --aot jit --out C:\Strata\out-engine
   ```

   The finished engine is in a version-named folder under `C:\Strata\out-engine` (for example
   `0.1.89-windows-x86_64-sycl`). Copy everything in that folder to `C:\Strata\engine\build-sycl-win` and continue with step 6.
   Building takes a long time and a lot of memory; close other programs.
