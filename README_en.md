<div align="center">

# NetEase UU Remote (GameViewer) — Non-Admin Portable Edition

**Zero Admin · Zero UAC · 100% Unmodified Official NetEase Binaries · Extract-and-Run Windows Portable ZIP**

[![Latest Release](https://img.shields.io/github/v/release/TfiyuenLau/Game-Viewer-Win-Portable?style=flat-square&logo=github&label=Latest%20Release)](https://github.com/TfiyuenLau/Game-Viewer-Win-Portable/releases/latest)
[![Auto Release](https://img.shields.io/github/actions/workflow/status/TfiyuenLau/Game-Viewer-Win-Portable/release-portable.yml?style=flat-square&logo=githubactions&label=Auto%20Release)](https://github.com/TfiyuenLau/Game-Viewer-Win-Portable/actions/workflows/release-portable.yml)
[![License: MIT](https://img.shields.io/github/license/TfiyuenLau/Game-Viewer-Win-Portable?style=flat-square&color=blue)](LICENSE)
[![Platform](https://img.shields.io/badge/Platform-Windows%2010%20%2F%2011-0078D6?style=flat-square)](https://github.com/TfiyuenLau/Game-Viewer-Win-Portable/releases/latest)

[简体中文](README.md) | **English**

[30-Second Quick Start](#30-second-quick-start) · [Capabilities & Limits](#capabilities--non-admin-boundaries) · [Configuration](#configuration-portableini--cli-flags) · [How It Works & Security](#how-it-works--security) · [Auto-Tracking & Gate](#automated-version-tracking--compatibility-gate) · [Build Locally](#local-build--verification) · [FAQ](#faq)

</div>

---

## Why This Project Exists / Key Highlights

On office PCs, lab workstations, or USB drives where you do not have Windows Administrator privileges, the stock NetEase UU Remote (`GameViewer`) installer demands UAC elevation, installs a `LocalSystem` Windows service and kernel drivers, and writes state to `C:\ProgramData`.

This project wraps the official binaries in a tiny, auditable, user-mode launcher and IAT forwarder shim so you can run NetEase UU Remote cleanly as a standard Windows user:

- **Zero Admin / Zero UAC / Zero Windows Service**: Runs entirely in standard user mode (`asInvoker`) without installing services or kernel drivers.
- **100% Unmodified Official Binaries**: `bin\GameViewer.exe` and `bin\GameViewerServer.exe` are never patched or modified—their original `NetEase (Hangzhou) Network Co., Ltd` Authenticode signatures remain completely intact.
- **True `.\Data\` Portable Isolation**: A ~10 KB `bin\version.dll` forwarder/IAT shim redirects `FOLDERID_ProgramData` and `FOLDERID_LocalAppData` into `.\Data\`, keeping host `C:\ProgramData` and `%LOCALAPPDATA%` untouched. Works cleanly from USB drives and paths with spaces or Unicode/Chinese characters.
- **Safe Side-by-Side Coexistence**: `isolate_ipc=auto` detects any existing host `GameViewerService` / `GameViewerServer` and automatically isolates IPC pipes, mutexes, and service-monitor events (`_PORTABLE` suffix) without interfering with the installed copy.
- **Zero Lingering Background Processes**: Manages `bin\GameViewerServer.exe` and `bin\GameViewer.exe` inside a Win32 Job Object (`JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`) with graceful `ServiceMonitor` teardown on exit.
- **Daily Auto-Tracking + 7-Point Compatibility Gate**: GitHub Actions checks NetEase's official feed daily, validates 7 binary/IPC/import invariants, runs an end-to-end smoke test on `windows-latest`, and automatically opens a diagnostic Issue instead of publishing a broken build if upstream changes break compatibility.

---

## 30-Second Quick Start

1. **Download**: Go to the [**Latest GitHub Release**](https://github.com/TfiyuenLau/Game-Viewer-Win-Portable/releases/latest) and download `GameViewer-Portable-<version>.zip` (plus optional `SHA256SUMS.txt` for checksum verification).
2. **Extract**: Unzip to any writable folder (Desktop, user folder, or USB drive—spaces and Unicode paths are fully supported).
3. **Launch**: Double-click **`GameViewerPortable.exe`**.

All portable data stays self-contained inside the extracted folder:

```text
GameViewer-Portable-<version>\
├── GameViewerPortable.exe        # Entry point (double-click to run)
├── GameViewerService.exe         # Lightweight user-mode supervisor (NOT a Windows Service)
├── portable.ini                  # Portable mode configuration
├── bin\                          # Unmodified official NetEase files + ~10 KB version.dll shim
├── Data\
│   ├── ProgramData\Netease\GameViewer\   # config.ini, user_info.ini, remote_assist_code.ini
│   └── LocalAppData\GameViewer\          # Client settings & WebView2 cache
├── config\                       # Codec capability caches & local settings
└── log\                          # portable-supervisor.log / client / server logs
```

---

## Capabilities & Non-Admin Boundaries

| Feature / Scenario | Portable Mode Status (Standard User) | Notes |
|---|---|---|
| **Controller (主控端)**<br>Login (SMS / QR / Auto), device list, remote view & control, clipboard, file transfer, WebView2 UI, remote terminal | ✅ **Fully Supported** | Requires Microsoft Edge WebView2 Runtime (preinstalled on Windows 10/11). |
| **Host (被控端, Degraded User-Mode)**<br>Standard interactive desktop capture, mouse/keyboard input, audio loopback, remote assist code | ✅ **Supported (User Desktop Scope)** | `GameViewerServer.exe` natively falls back to `SendInput` when `uuycinput.sys` is absent. |
| **UAC Secure Desktop / Lock Screen / Elevated Windows / `Ctrl+Alt+Del` (`SendSAS`)** | ❌ **Unavailable (Expected)** | Windows UIPI and Session-0 boundaries prevent Medium-IL standard user processes from capturing secure desktop or injecting input into High-IL windows. |
| **Kernel & Virtual Drivers**<br>`GameViewerIddDriver`, `ViGEmBus`, `uuycinput`, `nevaudio` | ❌ **Unavailable (Expected)** | Require Administrator privileges and driver installation; excluded cleanly and degraded gracefully by `GameViewerServer.exe`. |
| **Built-In Auto-Updater (`Upgrade.exe`)** | ⛔ **Disabled / Omitted** | Prevents UAC elevation prompts and self-overwrite corruption; download new portable Releases or rebuild locally. |
| **Registry Writes** | ℹ️ **Non-Admin `HKCU` Only** | Client UI preferences write to `HKCU\Software\Netease\GameViewer`; `HKLM` write failures are non-fatal and safely ignored. |

---

## Configuration (`portable.ini` & CLI Flags)

### 1. `portable.ini`

Located in the portable root folder (defaults shown):

```ini
[Portable]
redirect_paths=1
isolate_ipc=auto
keep_server_on_exit=0
```

| Option | Values | Default | Description |
|---|---|---|---|
| `redirect_paths` | `1` / `0` | `1` | Redirect `FOLDERID_ProgramData` and `FOLDERID_LocalAppData` into `.\Data\` (`0` uses host system paths). |
| `isolate_ipc` | `auto` / `1` / `0` | `auto` | `auto` appends `_PORTABLE` to the 5 GameViewer IPC/mutex/event names whenever an existing host `GameViewerService`/`GameViewerServer` is detected. |
| `keep_server_on_exit` | `0` / `1` | `0` | `0` gracefully signals and terminates `bin\GameViewerServer.exe` via Job Object when the UI exits; `1` leaves the server running. |

### 2. Command-Line Flags

```powershell
GameViewerPortable.exe [--isolated] [--no-shim] [--auto-run] [uuremote://...]
```

| Flag | Description |
|---|---|
| `--isolated` | Force isolated IPC namespace (`_PORTABLE` suffix) to run side-by-side with an installed copy of UU Remote. |
| `--no-shim` | Disable `ProgramData` / `LocalAppData` redirection (uses host paths). |
| Other arguments (`--auto-run`, `-w`, `uuremote://...`) | Forwarded directly to `bin\GameViewer.exe`. Re-launching `GameViewerPortable.exe` for the same folder activates the existing instance without spawning a duplicate server. |

---

## How It Works & Security

### Architecture Overview

```mermaid
flowchart TD
    User["GameViewerPortable.exe (Single-Instance Guard · CLI Entry)"] --> Sup["GameViewerService.exe (User-Mode Supervisor · asInvoker · Not SCM)"]
    Sup --> Job["Win32 Job Object (Auto-Kill on Close) + ServiceMonitor Event"]
    Job --> Svr["bin/GameViewerServer.exe (100% Unmodified · NetEase Signed)"]
    Job --> Cli["bin/GameViewer.exe (100% Unmodified · Launch Token · NetEase Signed)"]
    Svr -. Static Import .-> Shim["bin/version.dll (~10 KB · Forwards to System32 + In-Process IAT Shim)"]
    Cli -. Static Import .-> Shim
    Shim --> Data["Path Redirection: SHGetKnownFolderPath -> Data folder"]
    Shim --> Scm["Host SCM Protection: Blocks OpenServiceW(GameViewerService)"]
    Shim --> Ipc["Side-by-Side Isolation: Optional _PORTABLE IPC suffix"]
```

### Security & Trust Guarantees

1. **Zero Binary Modification**: `bin\GameViewer.exe` and `bin\GameViewerServer.exe` are extracted untouched from the official NetEase NSIS installer. Their `NetEase (Hangzhou) Network Co., Ltd` Authenticode signatures remain 100% valid, allowing `GameViewerServer.exe`'s own `WinVerifyTrust` IPC peer checks to pass natively.
2. **Strict Standard-User Scope**: No UAC bypass, no privilege escalation, and no kernel modifications. The root `GameViewerService.exe` is an open-source user-mode supervisor that satisfies the client's startup checks and manages clean Job Object teardown.
3. **Minimal Passthrough Shim**: `bin\version.dll` is compiled with `-nostdlib` importing only `KERNEL32.dll`, forwarding all 17 exports to `C:\Windows\System32\version.dll`. When `GV_PORTABLE_ROOT` is unset, it acts as a 100% pure passthrough.
4. **No Bundled Host System32 DLLs**: The build script strips the 5 OS-specific System32 DLLs copied by the stock installer (`dbghelp.dll`, `devobj.dll`, `profapi.dll`, `umpdc.dll`, `userenv.dll`) to prevent cross-OS crashes across Windows 10/11 builds.

> For a full technical breakdown of the NSIS installer layout, startup gates, IPC identifiers, and IAT shim design, see [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

---

## Automated Version Tracking & Compatibility Gate

The workflow [`.github/workflows/release-portable.yml`](.github/workflows/release-portable.yml) keeps releases synchronized safely:

1. **Daily Schedule + Manual Dispatch**: Runs daily at `17 2 * * *` UTC and supports manual `workflow_dispatch` (`installer_url`, `force_rebuild`, `dry_run`).
2. **Official Feed Resolution & Signature Verification**: [`scripts/resolve-latest-uuyc.ps1`](scripts/resolve-latest-uuyc.ps1) resolves NetEase's official redirect endpoint (`https://api.nrd.nie.163.com/api/v1/release/dl/1?channel=gwqd`), downloads the installer, and verifies its NetEase Authenticode signature.
3. **7-Point Compatibility Gate**: [`scripts/check-compatibility.ps1`](scripts/check-compatibility.ps1) validates 7 invariants before building (NetEase Authenticode signatures, launch GUID, `GameViewerService.exe` check, all 5 IPC/mutex/event names, static PE imports for `VERSION.dll` / `SHGetKnownFolderPath` / `OpenServiceW`, no upstream `version.dll` collision, and `asInvoker` manifests). If any invariant fails, publishing is **blocked** and an `upstream-breaking-change` GitHub Issue is automatically opened with the full diagnostic report.
4. **Cloud Build & E2E Smoke Test**: Compiles the 3 C components with `llvm-mingw`, builds `GameViewer-Portable-<version>.zip` + `SHA256SUMS.txt`, runs [`scripts/smoke-test-portable.ps1`](scripts/smoke-test-portable.ps1) on `windows-latest` (ZIP hygiene, Unicode + space extraction, live IPC & `Data\` redirection check, zero residual processes), and publishes GitHub Release `v<version>`.

---

## Local Build & Verification

### Prerequisites
- **PowerShell 5.1+** or **PowerShell 7+**
- **7-Zip** (`7z.exe` in `PATH` or `C:\Program Files\7-Zip\7z.exe`)
- **llvm-mingw** (`gcc.exe` + `windres.exe` in `PATH` or Scoop `llvm-mingw`)

### Commands

```powershell
# 1. (Optional) Download & Authenticode-verify the latest official installer from NetEase
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\resolve-latest-uuyc.ps1 -DownloadTo .\uuyc_latest.exe

# 2. (Optional) Run the 7-point compatibility gate standalone (also runs inside build-portable.ps1)
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check-compatibility.ps1 -InstallerPath .\uuyc_latest.exe

# 3. Build portable ZIP + SHA256SUMS.txt (auto-detects uuyc_*.exe in repo root if -InstallerPath is omitted)
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\build-portable.ps1 -InstallerPath .\uuyc_latest.exe -WriteChecksum

# 4. Run full local E2E smoke test (hygiene, Unicode+space extraction, live IPC & zero-residual teardown)
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\smoke-test-portable.ps1 -ZipPath .\dist\GameViewer-Portable-*.zip
```

<details>
<summary>📂 Repository Layout</summary>

| Path | Description |
|---|---|
| [`src/portable/common.h`](src/portable/common.h) | Shared path, INI, CLI, and per-folder mutex helpers |
| [`src/portable/GameViewerPortable.c`](src/portable/GameViewerPortable.c) | Thin user entry launcher (`GameViewerPortable.exe`) |
| [`src/portable/GameViewerService.c`](src/portable/GameViewerService.c) | User-mode supervisor, `ServiceMonitor` event host, and Job Object teardown |
| [`src/portable/version_shim.c`](src/portable/version_shim.c) / [`version_shim.def`](src/portable/version_shim.def) | Forwarder/IAT shim (`bin\version.dll`) source and export definitions |
| [`src/portable/app.rc`](src/portable/app.rc) / [`app.manifest`](src/portable/app.manifest) | `asInvoker` application manifest and resources |
| [`scripts/resolve-latest-uuyc.ps1`](scripts/resolve-latest-uuyc.ps1) | Official NetEase release resolver, downloader & signature verifier |
| [`scripts/check-compatibility.ps1`](scripts/check-compatibility.ps1) | 7-point binary/IPC/IAT compatibility gate |
| [`scripts/build-portable.ps1`](scripts/build-portable.ps1) | Reproducible unpack, compile, verify, and ZIP packaging script |
| [`scripts/smoke-test-portable.ps1`](scripts/smoke-test-portable.ps1) | Automated E2E portable verification script |
| [`.github/workflows/release-portable.yml`](.github/workflows/release-portable.yml) | Daily upstream check, build, smoke test & Release workflow |
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | Technical architecture & reverse-engineering reference |

</details>

---

## FAQ

<details>
<summary><strong>Q1: My PC already has the official NetEase UU Remote installed. Will this portable edition conflict with it?</strong></summary>

No. By default, `isolate_ipc=auto` detects any running host `GameViewerService` or `GameViewerServer` and automatically switches to an isolated `_PORTABLE` IPC namespace. `bin\version.dll` also blocks `OpenServiceW` calls targeting the host `GameViewerService`, and all portable state stays in `.\Data\` rather than `C:\ProgramData`. You can also pass `--isolated` or set `isolate_ipc=1` in `portable.ini` to force isolation unconditionally.

</details>

<details>
<summary><strong>Q2: The UI window is blank or complains about missing WebView2. How do I fix it?</strong></summary>

NetEase UU Remote's UI requires the **Microsoft Edge WebView2 Runtime**. Windows 11 and most updated Windows 10 systems include it by default. On stripped-down or older Windows 10 installations, install the Evergreen WebView2 Runtime from Microsoft and relaunch `GameViewerPortable.exe`.

</details>

<details>
<summary><strong>Q3: Why does antivirus / Windows Defender flag <code>GameViewerPortable.exe</code> or <code>bin\version.dll</code>?</strong></summary>

Unsigned, freshly compiled small C launchers and local `version.dll` proxy/forwarder DLLs commonly trigger generic heuristic false positives. You can independently verify trust by:
1. Checking `SHA256SUMS.txt` on the GitHub Release (built publicly on GitHub Actions);
2. Inspecting the digital signatures of `bin\GameViewer.exe` and `bin\GameViewerServer.exe` to confirm valid NetEase Authenticode signatures;
3. Auditing the concise C sources in [`src/portable/`](src/portable/) and building locally using the commands above.

Once verified, add the extracted portable folder to your antivirus exclusion list.

</details>

<details>
<summary><strong>Q4: Why can't I interact with UAC prompts, the lock screen, or elevated apps when hosting?</strong></summary>

This is an intentional Windows security boundary (UIPI and Session-0 Secure Desktop). A Medium-IL standard user process cannot capture the secure desktop or inject input into High-IL windows. This project never bypasses UAC or elevates privileges; if you need full unattended host capabilities (UAC, lock screen, virtual display/gamepad drivers), use the official NetEase installer on that machine.

</details>

<details>
<summary><strong>Q5: How do I upgrade to a newer release without losing my login and settings?</strong></summary>

Exit the running portable app, extract the new ZIP to a fresh folder, and copy over `.\Data\`, `.\config\`, and any customized `portable.ini` from your previous folder.

</details>

<details>
<summary><strong>Q6: How do I completely uninstall/remove it?</strong></summary>

Exit the app (its Job Object automatically terminates child processes) and delete the portable folder. Optionally, remove `HKCU\Software\Netease\GameViewer` from the Registry if you also want to clear user UI preferences.

</details>

---

## Disclaimer & License

> **Disclaimer**: This repository contains **only** open-source build tooling, user-mode portable wrapper/shim code, and CI automation. No proprietary or modified NetEase binaries are stored in this repository. Official NetEase binaries are fetched directly from NetEase's official download endpoint at build time and retain their original `NetEase (Hangzhou) Network Co., Ltd` Authenticode signatures untouched. This project is an independent community effort and is not affiliated with or endorsed by NetEase.

Open-source code in this repository is licensed under the [MIT License](LICENSE).
