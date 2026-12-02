# Netease UU Remote (GameViewer) — Non-Admin Portable Edition

Build and auto-release a clean, zero-Admin, zero-UAC, **unmodified-binary** portable ZIP edition of Netease UU Remote (`GameViewer`) for Windows 10/11.

> **Disclaimer**: This repository contains only open-source build tooling, user-mode portable wrapper/shim code, and CI automation. Official NetEase binaries are fetched directly from NetEase's official download endpoint at build time and retain their original `NetEase (Hangzhou) Network Co., Ltd` Authenticode signatures untouched.

---

## Key Features

- **100% unmodified official binaries**: `bin\GameViewer.exe` and `bin\GameViewerServer.exe` keep their original NetEase Authenticode signatures intact.
- **Zero Admin / Zero UAC / Zero Windows Service**: Runs in standard Windows user mode (`asInvoker`); simply extract the ZIP and double-click `GameViewerPortable.exe`.
- **True portable storage**: Redirects `FOLDERID_ProgramData` and `FOLDERID_LocalAppData` into `.\Data\` via a ~10 KB `bin\version.dll` forwarder/IAT shim, keeping host `C:\ProgramData` and `%LOCALAPPDATA%` clean.
- **Safe side-by-side coexistence**: `isolate_ipc=auto` automatically detects any installed `GameViewerService` / `GameViewerServer` on the host and isolates IPC pipes, mutexes, and service-monitor events (`_PORTABLE` suffix) without touching the host service.
- **Zero residual background processes**: Manages `bin\GameViewerServer.exe` and `bin\GameViewer.exe` inside a Win32 Job Object (`JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`) with graceful `ServiceMonitor` shutdown on exit.
- **Automated upstream tracking & compatibility gate**: Daily GitHub Actions check resolves NetEase's official release feed, verifies 7 binary/IPC/IAT invariants before building, runs an end-to-end smoke test on `windows-latest`, and publishes GitHub Releases automatically (or opens a diagnostic Issue if a breaking upstream change is detected).

---

## Download (GitHub Releases)

1. Go to [**Releases**](https://github.com/TfiyuenLau/Game-Viewer-Win-Portable/releases) and download the latest `GameViewer-Portable-<version>.zip` (and optional `SHA256SUMS.txt`).
2. Extract to any writable folder (USB drive, Desktop, etc. — supports spaces and Unicode/Chinese paths).
3. Double-click **`GameViewerPortable.exe`**.

All portable data stays inside the extracted folder:
- `.\Data\ProgramData\Netease\GameViewer\` — `config.ini`, `user_info.ini`, `user_setting.ini`, `remote_assist_code.ini`
- `.\Data\LocalAppData\GameViewer\` — client settings and Microsoft Edge WebView2 cache (`webviewcache\EBWebView\`)
- `.\config\` — codec capability caches and popup/sensor configs
- `.\log\` — `portable-supervisor.log`, `client\`, and `server\` logs

---

## Command-Line Flags & `portable.ini`

```text
GameViewerPortable.exe [--isolated] [--no-shim] [--auto-run] [uuremote://...]
```

- `--isolated`: Force isolated IPC namespace (`_PORTABLE` suffix) so portable runs side-by-side with an installed GameViewer.
- `--no-shim`: Disable `ProgramData`/`LocalAppData` path redirection (uses host paths).
- Other arguments (`--auto-run`, `-w`, `uuremote://...`) are forwarded cleanly to `bin\GameViewer.exe`. Re-launching `GameViewerPortable.exe` for the same folder activates the existing instance without spawning a duplicate server.

`portable.ini` (in the portable root folder):

```ini
[Portable]
redirect_paths=1
isolate_ipc=auto
keep_server_on_exit=0
```

| Option | Values | Default | Description |
|---|---|---|---|
| `redirect_paths` | `1` / `0` | `1` | Redirect `FOLDERID_ProgramData` and `FOLDERID_LocalAppData` into `.\Data\`. |
| `isolate_ipc` | `auto` / `1` / `0` | `auto` | `auto` appends `_PORTABLE` to GameViewer IPC/mutex/event names whenever an existing host `GameViewerService`/`GameViewerServer` is detected. |
| `keep_server_on_exit` | `0` / `1` | `0` | `0` gracefully signals and terminates `bin\GameViewerServer.exe` via Job Object when the UI exits; `1` leaves the server running. |

---

## Automated Upstream Update & Release Pipeline

The workflow [`.github/workflows/release-portable.yml`](.github/workflows/release-portable.yml) keeps portable releases synchronized with NetEase UU Remote updates:

1. **Schedule + Manual Trigger**: Runs daily (`17 2 * * *` UTC) and supports manual `workflow_dispatch` (with optional `installer_url`, `force_rebuild`, and `dry_run` inputs).
2. **Version Resolution (`scripts/resolve-latest-uuyc.ps1`)**: Queries `https://api.nrd.nie.163.com/api/v1/release/dl/1?channel=gwqd` (HTTP 302 `Location`) to resolve the latest official version and CDN URL, and verifies the NetEase Authenticode signature after download.
3. **Compatibility Gate (`scripts/check-compatibility.ps1`)**: Validates 7 invariants on the unpacked payload (Authenticode, launch GUID, `GameViewerService.exe` gate, 5 IPC/event/mutex names, static PE imports for `VERSION.dll` / `SHGetKnownFolderPath` / `OpenServiceW`, no `version.dll` collision, `asInvoker` manifests). If an upstream upgrade changes any invariant, release publishing is blocked and an `upstream-breaking-change` GitHub Issue is automatically opened with diagnostic details.
4. **Build & E2E Smoke Test**: Compiles the 3 C components with `llvm-mingw`, builds `GameViewer-Portable-<version>.zip` + `SHA256SUMS.txt`, runs `scripts/smoke-test-portable.ps1` on `windows-latest`, and publishes the GitHub Release `v<version>`.

---

## Local Rebuild & Verification

### Prerequisites
- **7-Zip** (`7z.exe` in `PATH` or `C:\Program Files\7-Zip\7z.exe`)
- **llvm-mingw** (`gcc.exe` + `windres.exe` in `PATH` or Scoop `llvm-mingw`)
- PowerShell 5.1+ or PowerShell 7+

### Commands

```powershell
# 1. (Optional) Download the latest official installer directly from NetEase
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\resolve-latest-uuyc.ps1 -DownloadTo .\uuyc_latest.exe

# 2. Check compatibility gate (also runs automatically inside build-portable.ps1)
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check-compatibility.ps1 -InstallerPath .\uuyc_latest.exe

# 3. Build portable ZIP + SHA256SUMS.txt (auto-detects uuyc_*.exe if -InstallerPath is omitted)
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\build-portable.ps1 -InstallerPath .\uuyc_latest.exe -WriteChecksum

# 4. Run full local E2E smoke test (ZIP hygiene, Unicode+space extraction, live IPC & zero-residual teardown)
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\smoke-test-portable.ps1 -ZipPath .\dist\GameViewer-Portable-*.zip
```

---

## Capabilities & Non-Admin Limitations

| Feature / Scenario | Status in Portable Mode (Standard User) | Notes |
|---|---|---|
| **Controller (主控端)** — Login (SMS / QR / Auto), device list, remote view & control, clipboard, file transfer, WebView2 UI, remote terminal | **Fully Supported** | Requires Microsoft Edge WebView2 Runtime (preinstalled on Windows 10/11). |
| **Host (被控端, Degraded User-Mode)** — Standard interactive desktop capture, mouse/keyboard input, audio loopback, remote assist code | **Supported (User Desktop Scope)** | `GameViewerServer.exe` natively falls back to `SendInput` when `uuycinput.sys` is absent. |
| **UAC Secure Desktop / Lock Screen / Elevated Windows / Ctrl+Alt+Del (`SendSAS`)** | **Unavailable (Expected)** | Windows UIPI/Session-0 security boundaries prevent Medium-IL user processes from capturing secure desktop or injecting input into High-IL windows. |
| **Kernel Drivers** (`GameViewerIddDriver`, `ViGEmBus`, `uuycinput`, `nevaudio`) | **Unavailable (Expected)** | Require Administrator + driver installation; omitted cleanly and degraded gracefully by `GameViewerServer.exe`. |
| **Auto-Update (`Upgrade.exe`)** | **Disabled / Omitted** | Prevents UAC elevation prompts and self-overwrite corruption; download new portable Releases or rebuild locally. |
| **Registry Writes** | **Non-Admin HKCU Only** | `HKLM` writes fail silently and are non-fatal. Client UI state writes to `HKCU\Software\Netease\GameViewer`. |

---

## Repository Layout

- [src/portable/common.h](src/portable/common.h) — Shared path, INI, CLI, and per-folder mutex helpers
- [src/portable/GameViewerPortable.c](src/portable/GameViewerPortable.c) — Thin user entry point
- [src/portable/GameViewerService.c](src/portable/GameViewerService.c) — User-mode supervisor, `ServiceMonitor` event host, and Job Object teardown
- [src/portable/version_shim.c](src/portable/version_shim.c) & [src/portable/version_shim.def](src/portable/version_shim.def) — Forwarder/IAT shim (`bin\version.dll`)
- [scripts/resolve-latest-uuyc.ps1](scripts/resolve-latest-uuyc.ps1) — Official NetEase release resolver & downloader
- [scripts/check-compatibility.ps1](scripts/check-compatibility.ps1) — 7-point binary/IPC/IAT compatibility gate
- [scripts/build-portable.ps1](scripts/build-portable.ps1) — Reproducible unpack, compile, verify, and ZIP build script
- [scripts/smoke-test-portable.ps1](scripts/smoke-test-portable.ps1) — Automated E2E portable verification script
- [.github/workflows/release-portable.yml](.github/workflows/release-portable.yml) — Daily upstream check, build, smoke test & Release workflow
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — Technical architecture & reverse-engineering reference
