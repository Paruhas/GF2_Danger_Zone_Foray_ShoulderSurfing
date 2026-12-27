# Project Context & AI Reference Guide

> **Document Purpose:** Persistent operational context and technical reference for developers and AI assistants working on this fork of `GF2_Danger_Zone_Foray_ShoulderSurfing`. Documents architecture, custom changes, `.env` configuration, troubleshooting, upstream sync, and release packaging.

---

## 1. Project Overview

* **Project Name:** `GF2_Danger_Zone_Foray_ShoulderSurfing`
* **Upstream Author (`upstream`):** [Kesunorin](https://github.com/Kesunorin/GF2_Danger_Zone_Foray_ShoulderSurfing)
* **Fork Repository (`origin`):** [Paruhas](https://github.com/Paruhas/GF2_Danger_Zone_Foray_ShoulderSurfing)
* **Branches:**
  * `main` — Mirrors `upstream/main` cleanly (never commit personal edits directly here).
  * `english` — Personal branch containing English UI localization, `.env` path config, multi-client coexistence, and release packaging (rebased onto `main`).
* **Target Game:** *Girls' Frontline 2: Exilium (少女前线2：追放)*
* **Target Game Mode:** Danger Zone Foray (危区探遗 / internal code name: `DarKov`)
* **Current Mod Version:** `0.59.1.1` (`GF2ShoulderSurfingV59.dll`)
* **Compatible Game Version:** Automatic semantic binding matching at startup (`4.0.5136.15767.30501.3457` and above)
* **Technology Stack:**
  * C++17 (MSVC x64, compiled statically with `/MT`)
  * [MinHook](https://github.com/TsudaKageyu/minhook) (x64 function hooking)
  * Unity HybridCLR / IL2CPP ABI hooking on `Assembly-CSharp.dll`
  * Win32 API & GDI/UI overlay (`SettingsPanel.h`)
  * PowerShell 5.1/7 for build, launcher, and release packaging scripts

> ⚠️ **Risk & Safety Assessment:**
> - **Malware / Virus:** Zero network calls, zero file stealers, zero persistence mechanisms.
> - **Game Account Safety:** High risk of game ban if detected. Mod uses runtime memory injection on game assembly. Do not use on primary accounts.

---

## 2. Zero-Code Client Discovery & Local Environment Configuration (`.env`)

End users do **not** need `.env`: `GameClient.ps1` automatically discovers Steam Global (`libraryfolders.vdf` + `appmanifest_3308670.acf` [HaoPlay] & `appmanifest_3347400.acf` [Darkwinter]), Bilibili CN (`Uninstall\GF2_Exilium` + fixed drives), and Official Standalone (`HKLM\SOFTWARE\WOW6432Node\GF2Exilium`), and persists any user-browsed portable executable in `build/saved-clients.json` (gitignored).

For power users or developers building from source, copy `.env.example` to `.env` (gitignored) when needed:

* `GF2_DEFAULT_CLIENT` — Optional default server selector (`ask`, `steam`, `bilibili`, `official`, `haoplay`, `darkwinter`) to skip the GUI picker when multiple clients exist.
* `GF2_STEAM_EXE` / `GF2_BILIBILI_EXE` / `GF2_OFFICIAL_EXE` / `GF2_GAME_EXE` — Optional custom paths merged into the discovered client list.
* `MSVC_ROOT` / `SDK_ROOT` / `SDK_VERSION` — Optional portable MSVC x64 and Windows SDK paths for `Build.ps1` when not running inside an **x64 Visual Studio Developer PowerShell**.

Because `Build.ps1` compiles with `/MT` and links only `user32.lib` and `gdi32.lib`, the resulting `build/GF2Loader.exe` and `build/GF2ShoulderSurfingV<XX>.dll` are portable across Windows x64 machines without needing a compiler or VC++ Redistributable on the target PC.

---

## 3. Architecture & Internal Mechanics

### A. Unity HybridCLR / IL2CPP Metadata Model
Girls' Frontline 2 uses Unity with HybridCLR / IL2CPP on Windows x64.
- `GameAssembly.dll` provides runtime metadata and exported C functions (`il2cpp_domain_get`, `il2cpp_thread_attach`, etc.).
- Managed classes reside in `Assembly-CSharp.dll`.
- **Obfuscation:** Game classes and methods are obfuscated with rotating alphabetical names (e.g., `JDHIOAAODNO` → `NOIBENINIII`). Major game updates or hotfixes often rename these classes.

### B. Dynamic Binding & Migration Engine
1. **Binding Catalog (`src/BindingCatalog.h`):** Stores structural catalogs (field layouts, type signatures, method parameter counts) for target game classes.
2. **Binding Migration (`src/BindingMigration.h`):** Added in v0.54.0, rewritten in v0.55.0. Contains dynamic mapping rules linking legacy obfuscated class names to updated game versions.
3. **Dynamic Resolver (`src/DynamicBindings.inc`):** `Api::find()` inspects metadata at runtime, checks shapes, and resolves migrated types dynamically.

### C. Injection & Hooking Model
1. **Injector (`src/Loader.cpp` compiled as `GF2Loader.exe`):**
   - Locates `GF2_Exilium.exe` using `CreateToolhelp32Snapshot`.
   - Checks if any version of `GF2ShoulderSurfing*.dll` is already loaded in the remote process.
   - Allocates remote memory via `VirtualAllocEx`, writes the DLL path via `WriteProcessMemory`, and invokes `LoadLibraryW` via `CreateRemoteThread`.
2. **Runtime Initialization (`src/ShoulderSurfing.cpp`):**
   - `DllMain` starts an initialization thread running `initialize()`.
   - `initialize()` attaches to the IL2CPP domain, validates ABI and structural bindings, installs MinHook hooks, and initializes the settings panel.
   - On success, writes `[INFO] READY: controls from [Keys], Esc releases` to `build/GF2ShoulderSurfingV<XX>.log`.

### D. Process Lifecycle & In-Memory Lock Rules
> [!IMPORTANT]
> **One Mod Injected Per Process Lifetime:**
> - Once `GF2ShoulderSurfing*.dll` is injected into `GF2_Exilium.exe`, Windows cannot cleanly unload/swap the hooked module in place.
> - If mod initialization fails (e.g., `Missing structural class`), or after rebuilding a new DLL, **restart `GF2_Exilium.exe`** before re-attaching.

---

## 4. Fork Modifications (on `english` branch)

1. **English Settings Menu (`src/SettingsPanel.h`):** Translated all Chinese labels, tabs (`Camera`, `Aiming`, `Controls`), buttons, and tooltips to English using `Segoe UI`.
2. **Portable `.env` Configuration (`Run-GameAndMod.ps1`, `Build.ps1`, `.env.example`):**
   - `Run-GameAndMod.ps1` loads `.env` (`GF2_GAME_EXE`) first, then checks the official registry key (`HKLM\SOFTWARE\WOW6432Node\GF2Exilium`), then common Bilibili default paths (`C:\` and `D:\`).
   - `Build.ps1` loads `MSVC_ROOT` / `SDK_ROOT` / `SDK_VERSION` from `.env` if Visual Studio developer shell env vars are not set.
3. **Multi-Client Coexistence (`Run-GameAndMod.ps1`, `Attach-Mod.ps1`):** Filters running `GF2_Exilium.exe` processes by executable path so Global (Steam) and CN (Bilibili) clients do not conflict.
4. **Antivirus & File-Lock Hardening (`GF2Loader.exe`, `Run-GameAndMod.ps1`):** Renamed injector output to `GF2Loader.exe` and launcher script to `Run-GameAndMod.ps1`/`.cmd`; wrapped log reads in `try/catch [IO.IOException]`.
5. **Release Packager (`Package-Release.ps1`):** Packages runtime scripts (`Run-GameAndMod.*`, `Attach-Mod.*`, `Prepare-Bindings.ps1`, `BindingCache.ps1`, `.env.example`), binaries (`GF2Loader.exe`, `GF2ShoulderSurfingV<XX>.dll`, `GF2BindingDump.dll`), and the standalone matcher (`build/matcher/`) into `release/GF2ShoulderSurfing-v<Version>-EN.zip` for GitHub Releases.
6. **Cold-Start `GameAOTLoader` File-Lock Protection (`BindingCache.ps1`, `Prepare-Bindings.ps1`, `tests/*.ps1`):** Replaces `Get-FileHash` (`FileShare.Read`) with `Get-SharedFileSha256` (`FileShare.ReadWrite | FileShare.Delete`) and adds `Wait-BindingIdentity` directory-metadata quiet-window polling (`1500 ms`) so hashing never collides with `GameAOTLoader.ExpendDllFile` or `Directory.RecursiveDelete` unpacking `ClientRes_Windows/<version>/Codes/*.dll.bytes`; updates `tests/*.ps1` to support `Run-GameAndMod.ps1`.
7. **Zero-Code Multi-Client GUI Selector, Concurrent Dual-Client Support & Pre-flight `DarKov` Detection (`GameClient.ps1`, `Run-GameAndMod.*`, `Attach-Mod.*`, `Prepare-Bindings.ps1`):**
   - Auto-discovers Steam Global (HaoPlay `3308670` & Darkwinter `3347400`), Bilibili CN (`Uninstall\GF2_Exilium`), Official Standalone, and `build/saved-clients.json`, resolving outer launcher folders to the inner Unity `GF2_Exilium.exe` (`GameAssembly.dll` + `GF2_Exilium_Data`).
   - Provides a native WinForms (`System.Windows.Forms` via STA wrapper) client/process picker with `Browse GF2_Exilium.exe...` (`OpenFileDialog`) and full English launcher diagnostics.
   - Launches Steam clients via `steam.exe -applaunch <AppId>` to avoid `PnSDKCPP.dll` `SteamAPI_RestartAppIfNecessary` false-exit failures, and serializes concurrent dual-client binding publication via `Local\GF2ShoulderSurfing-AttachGlobal`.
   - Checks PE `Assembly-CSharp.dll.bytes` for `DarKovGameRoot` in `<50 ms`: launches pre-4.0 (`3.x`) Global clients in Launch-Only mode without injecting any DLL, and automatically enables semantic matching + injection once `4.0+` arrives.
8. **Self-Sufficient Patch Maintenance Tooling (`tools/Update-Baseline.ps1`, `update/match_bindings.py`):** Adds `--format baseline` (preserving `requiredLiterals` & `exactRole`) and `--diagnose` to `match_bindings.py` plus `tools/Update-Baseline.ps1` (kept out of end-user ZIPs) so maintainers can diagnose breaking game updates or roll `update/baseline.json` + `src/BindingMigration.h` + `src/BindingProfile.h` forward independently of upstream.

---

## 5. Key Artifacts in `build/` (gitignored)

* `build/GF2Loader.exe` — Standalone injector targeting `GF2_Exilium.exe`
* `build/GF2ShoulderSurfingV59.dll` — Injected mod DLL with English Settings GUI
* `build/GF2BindingDump.dll` — Runtime IL2CPP metadata collector for automatic semantic binding matching
* `build/matcher/GF2BindingMatcher.exe` — Standalone semantic binding matcher (+ `baseline.json` and `_internal/` runtime)
* `build/GF2ShoulderSurfing.bindings` — Auto-generated active binding profile (cached in `.cache/bindings/`)
* `build/GF2ShoulderSurfing-launcher.log` — Launcher execution log
* `build/GF2ShoulderSurfingV59.log` — Runtime mod execution log inside the game
* `build/GF2ShoulderSurfing.ini` — User configuration (auto-generated on first run; edited via F10 GUI)

---

## 6. Controls & Keybindings Reference

| Key | Function | Description |
| :---: | :--- | :--- |
| **`F7`** | **Toggle Camera** | Switch between default game camera and over-the-shoulder view |
| **`F6`** | **Swap Shoulder** | Switch between left and right shoulder |
| **`F8`** | **Capture / Release Mouse** | Manually lock or release the mouse cursor |
| **`F9`** | **Reload Config** | Reload `.ini` configuration file from disk |
| **`F10`** | **Settings Panel** | Toggle the GUI configuration window (`Esc` to close) |

---

## 7. How to Run

### Method 1: Automatic Launch (One-Click)
Run `Run-GameAndMod.cmd` (or `.\Run-GameAndMod.ps1`). Launches `GF2_Exilium.exe` (from `.env`, registry, or default Bilibili paths), runs automatic semantic binding matching/cache verification, and injects `GF2ShoulderSurfingV59.dll` once loaded.

### Method 2: Manual Attach (Game Already Running)
Launch the game through its normal launcher, then run `Attach-Mod.cmd` (or `.\Attach-Mod.ps1`).

---

## 8. AI Agent Troubleshooting Playbook

| Error / Symptom | Root Cause | Resolution Strategy |
| :--- | :--- | :--- |
| `INITIALIZATION FAILED: Missing structural class: <NAME>` | Game updated; obfuscated class name changed. | Run `git fetch upstream`. Check if upstream updated `BindingMigration.h`, sync `main`, rebase `english`, and rebuild. |
| `Mod already loaded. F7 toggles it; restart the game...` | A mod DLL is already loaded in the current game process. | Close `GF2_Exilium.exe` completely, relaunch, then run `Attach-Mod.cmd`. |
| `LINK : fatal error LNK1104: cannot open file 'GF2ShoulderSurfingV*.dll'` | Game is running and locking the DLL. | Close `GF2_Exilium.exe` before running `.\Build.ps1`. |
| `Game not found (GF2_Exilium.exe)` | Custom/Bilibili install path not detected. | Copy `.env.example` to `.env` and set `GF2_GAME_EXE=...`, or launch the game manually and run `Attach-Mod.cmd`. |
| `检测到多个目标游戏进程，请只保留一个` | Multiple instances of `GF2_Exilium.exe` running. | Close extra `GF2_Exilium.exe` processes or specify `-GamePid` to `Attach-Mod.ps1`. |
| `等待模组 READY 超时` | Game still loading assets or at login screen. | Wait until in the main menu / 3D scene before attaching. |
| `FAILED：游戏在等待期间退出` | Game exited during cold start (e.g., `GameAOTLoader` self-cleaning corrupt `ClientRes_Windows\<ver>\Codes\` or finishing a patch restart). | Re-run `Run-GameAndMod.cmd`; `Wait-BindingIdentity` waits for `Codes\*.dll.bytes` extraction to settle without holding write/delete locks. |
| Antivirus quarantines `GF2Loader.exe` or DLL | False positive heuristic on DLL injection. | Add the mod directory (or `build\`) to Windows Defender exclusions. |

---

## 9. Upstream Sync & GitHub Release Workflow (Approach A: Rebase)

When `Kesunorin` releases updates on `upstream/main`:

### Step 1: Sync `main` with `upstream`
```powershell
git checkout main
git pull upstream main
git push origin main
```

### Step 2: Rebase `english` onto `main`
```powershell
git checkout english
git rebase main
```
*Conflict note:* Usually the only conflict is in `Get-ModRelease` inside `Run-GameAndMod.ps1` (originally `Start-GameAndMod.ps1`). Keep the `GF2Loader.exe` logic and bump `Version` and `Dll` to the new upstream values, then `git add Run-GameAndMod.ps1 && git rebase --continue`.

### Step 3: Build, Package & Push
```powershell
.\Build.ps1
.\Package-Release.ps1
git push --force-with-lease origin english
```

### Step 4: Publish on GitHub Releases
1. Open the fork's **Releases** page on GitHub → **Draft a new release**.
2. Create a new tag (e.g. `v0.59.1.1-en`) targeting branch **`english`**.
3. Attach `release/GF2ShoulderSurfing-v<Version>-EN.zip` and publish.

---

## 10. Self-Sufficient Patch Maintenance Playbook (No-Upstream Update Guide)

You do **not** need to wait for `Kesunorin` (`upstream`) when the game updates:

1. **Routine Game Patches & Steam Global 4.0 Arrival (No Build Needed):**
   - `GF2BindingDump.dll` + `GF2BindingMatcher.exe` automatically capture live IL2CPP metadata, decrypt HybridCLR method bodies (`update/managed_code.py`), and match renamed obfuscated classes/fields/methods against `build/matcher/baseline.json` at startup.
2. **Diagnosing a New Patch or Checking Drift (Read-Only):**
   - Launch the updated game to the main menu, then run:
     ```powershell
     .\tools\Update-Baseline.ps1 -Mode Diagnose
     ```
   - If all 51 types, 79 fields, and 10 methods match, no code changes are required.
   - If a major game patch rewrote a `GF.DarKov` class and caused a Fail-Closed stop, `-Mode Diagnose` outputs the exact missing/ambiguous logical type and the top 5 closest live candidate classes (by structural shape overlap) into `.cache/baseline-maintenance/<timestamp>/diagnostic-report.json`.
3. **Rolling `baseline.json` Forward Across Major Patches (Preventing Cumulative Drift):**
   - While the updated game is running at the main menu (and matching succeeds), run:
     ```powershell
     .\tools\Update-Baseline.ps1 -Mode Refresh
     .\Build.ps1
     .\Package-Release.ps1
     ```
   - This atomically refreshes `update/baseline.json`, `src/BindingMigration.h`, and `baselineIdentity` in `src/BindingProfile.h`, verifies round-trip profile issuance, and rebuilds the release binaries and standalone matcher.
