# Architecture & Reverse-Engineering Reference

This document summarizes the technical findings behind **Game-Viewer-Win-Portable**, explaining how Netease UU Remote (`GameViewer`, baseline `v4.49.0.6162`) starts, communicates, stores data, and runs cleanly under a standard non-administrator Windows account without modifying any official signed binaries.

---

## 1. NSIS Installer Layout & Portability Traps

- **Installer container**: Standard x86 Unicode NSIS package (`requireAdministrator` manifest), containing:
  - `$PLUGINSDIR\` — installer-only NSIS plugins (`AccessControl.dll`, `SimpleSC.dll`, `ShellExecAsUser.dll`, etc.).
  - Payload directory (e.g., `$_38_\`) — extracted to `$INSTDIR\<version>\` and atomically swapped to `$INSTDIR\bin\`.
- **Root duplicates in installed mode**:
  - Stock `$INSTDIR\GameViewer.exe` is a copy of `bin\GameViewerLauncher.exe`. **Do not ship it in portable builds**: it queries `HKLM\SOFTWARE\Netease\GameViewerSetup\instDir` *first* and only falls back to its own directory when the registry value is absent.
  - Stock `$INSTDIR\GameViewerService.exe` is an SCM-only service wrapper (`StartServiceCtrlDispatcherW` -> error `1063` outside SCM, hard-exits immediately).
- **Critical System32 pre-copy trap**:
  - During installation, NSIS copies `dbghelp.dll`, `devobj.dll`, `profapi.dll`, `umpdc.dll`, and `userenv.dll` from the target host's `C:\Windows\System32` into `$INSTDIR\` and `$INSTDIR\bin\` (as a `LocalSystem` DLL-hijacking defense).
  - **Never bundle these 5 DLLs in a portable ZIP**: OS-build-specific System32 DLLs (e.g., Windows 11 24H2) can fail or crash on other Windows 10/11 builds. Omitting them lets Windows load each machine's native System32 copies normally.
- **Files safely excluded from portable builds**:
  - `$PLUGINSDIR\`, `Uninstall.exe`, `drivers\` (kernel/UMDF drivers requiring Admin), `PsExec64.exe`, `MicrosoftEdgeWebview2Setup.exe`, `cleanup_utils.exe`, `Upgrade.exe` (self-updater invoking UAC), `GameViewerHealthd.exe` (optional watchdog), stock `GameViewerLauncher.exe`, and stock `GameViewerService.exe`.

---

## 2. Startup Chain & Hard Gates

Even for **Controller (主控端)** mode, `bin\GameViewer.exe` cannot run standalone without `bin\GameViewerServer.exe`:
- `LoginModel` blocks authentication (`device_not_initialized`) until `GameViewerServer.exe` emits `IpcDeviceInited` over Named Pipe IPC.
- All login flows (`login_sms`, `login_qr_code`, `auto_login`, `logout`) are dispatched via `IpcSvrProxy` to `GameViewerServer.exe`.

Three startup gates govern execution:

1. **Launch Token Gate (`bin\GameViewer.exe`)**:
   - Requires the exact CLI argument `4B6671A6-B8EA-4597-A9B7-3EFA8575855F` (otherwise logs `"Check Launch Source Failed"` and exits).
2. **Service Process Gate (`bin\GameViewer.exe`)**:
   - Scans running processes via `CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0)` comparing only the executable filename (`_wcsicmp(pe.szExeFile, L"GameViewerService.exe")`).
   - If **absent**: invokes `ShellExecuteExW("runas", "net.exe", "start \"GameViewerService\"")` -> triggers UAC and hard-exits if cancelled.
   - If **present**: calls `OpenServiceW(L"GameViewerService", SERVICE_USER_DEFINED_CONTROL)` + `ControlService(..., 133)` and **ignores the boolean return value** (zero UAC prompt).
3. **`ServiceMonitor` Keep-Alive Gate (`bin\GameViewerServer.exe`)**:
   - `GameViewerServer.exe` checks `OpenEventW(EVENT_ALL_ACCESS, FALSE, L"Global\\Session-390E1176-E8F4-4474-A211-B8BC0511F864")`.
   - If the event does not exist (or is signaled), `GameViewerServer.exe` triggers `onServiceQuit("Service Not Exist")` and exits cleanly.

### How Our User-Mode Supervisor Resolves All Three Gates

Our root `GameViewerService.exe` (literally named `GameViewerService.exe`, `asInvoker`, NOT an SCM service):
1. Creates a Win32 Job Object (`JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`) for leak-free child teardown.
2. Creates the `ServiceMonitor` manual-reset event (`Global\Session-390E1176-E8F4-4474-A211-B8BC0511F864`, suffixed with `_PORTABLE` when isolated).
3. Spawns unmodified `bin\GameViewerServer.exe` (`CREATE_NO_WINDOW`) inside the Job Object and waits for readiness mutex `Global\GAMEVIEWER-IPC-SERVER-INIT-KEY-E59D03D6-1522-430B-8EEA-35904D724BC7`.
4. Spawns unmodified `bin\GameViewer.exe 4B6671A6-B8EA-4597-A9B7-3EFA8575855F` (forwarding user CLI arguments) inside the Job Object.
5. On UI exit (unless `keep_server_on_exit=1`), signals the `ServiceMonitor` event for graceful server shutdown and closes the Job Object.

---

## 3. Path Resolution, Registry & Signature Verification

### Path Resolution (`ProductPaths`)
- `bin\GameViewer.exe` and `bin\GameViewerServer.exe` call `SHELL32.dll!SHGetKnownFolderPath` directly for:
  - `FOLDERID_ProgramData` (`C:\ProgramData\Netease\GameViewer\` -> `config.ini`, `user_info.ini`, `global_config.ini`, `remote_assist_code.ini`)
  - `FOLDERID_LocalAppData` (`%LOCALAPPDATA%\GameViewer\` -> settings and `webviewcache\EBWebView\`)
- Environment variables (`%PROGRAMDATA%`, `%LOCALAPPDATA%`) are **ignored** by `SHGetKnownFolderPath`.

### Registry Dependencies
- All `HKLM` writes by `GameViewerServer.exe` (`HttpServerPort`, `PluginManagerServer\HttpServerPort`) are **non-fatal** when running as a standard user; `bin\GameViewer.exe` never reads `HttpServerPort`.
- Client UI state is written to `HKCU\Software\Netease\GameViewer` (writable by standard users without elevation).

### Authenticode & `.sig` Files
- `GameViewerServer.exe.sig` and `DriverHelper.exe.sig` are verified solely by kernel drivers (`uuycinput.sys`, `nevaudio.sys`) and are unused in user mode.
- `GameViewerServer.exe` runs `WinVerifyTrust` on Named Pipe peers (`NetEase (Hangzhou) Network Co., Ltd`). Keeping `bin\GameViewer.exe` and `bin\GameViewerServer.exe` **100% unmodified** preserves all original signatures.

---

## 4. `bin\version.dll` Forwarder & In-Process IAT Shim

`VERSION.dll` is statically imported by `GameViewer.exe`, `GameViewerServer.exe`, `Qt5Core.dll`, and `uuyc-cli.exe`, is **not** in `KnownDLLs`, is not shipped by the NSIS installer, and has 17 stable named exports.

- Built with `-nostdlib` importing **only** `KERNEL32.dll`, forwarding all 17 exports (`@1..@17`) directly to `C:\Windows\System32\version.*`.
- When `GV_PORTABLE_ROOT` is unset: acts as a **100% pure passthrough**.
- When `GV_PORTABLE_ROOT` is set by portable `GameViewerService.exe`:
  1. **Path redirection (`GV_PORTABLE_REDIRECT=1`)**: IAT-hooks `SHELL32.dll!SHGetKnownFolderPath` in the main module and `Qt5Core.dll` to return `<GV_PORTABLE_ROOT>\Data\ProgramData` and `<GV_PORTABLE_ROOT>\Data\LocalAppData` via `CoTaskMemAlloc`.
  2. **Host SCM isolation**: IAT-hooks `ADVAPI32.dll!OpenServiceW` so opening `"GameViewerService"` returns `ERROR_SERVICE_DOES_NOT_EXIST` instead of sending control code `133` to any installed host service.
  3. **Side-by-side IPC isolation (`GV_PORTABLE_IPC_SUFFIX`)**: When `isolate_ipc=1` (or `isolate_ipc=auto` detects an existing host `GameViewerService` / `GameViewerServer`), suffixes the 5 exact IPC/mutex/event names across the main module, `Qt5Core.dll`, and `Qt5Network.dll`:
     - `_GAME_VIEWER_SERVER_INSTANCE_MUTEX_`
     - `Global\GAMEVIEWER-IPC-SERVER-INIT-KEY-E59D03D6-1522-430B-8EEA-35904D724BC7`
     - `\\.\pipe\Global\GAMEVIEWER-IPC-SERVER-8C83A13E-D2C4-450C-B69E-6427B73FBD7B`
     - `Global\Session-390E1176-E8F4-4474-A211-B8BC0511F864`
     - `uu-guest-122D7478-9128-43AF-AB6E-9350D31F436D` (and `\\.\pipe\uu-guest-...`)

---

## 5. Automated Upgrade Compatibility Gate

Whenever NetEase releases a new `uuyc_*.exe` installer, `scripts/check-compatibility.ps1` validates 7 invariants before any build or Release is published:
1. Valid `NetEase` Authenticode signatures on `GameViewer.exe` and `GameViewerServer.exe`.
2. Launch token `4B6671A6-B8EA-4597-A9B7-3EFA8575855F` present in both `GameViewer.exe` and `GameViewerLauncher.exe`.
3. `GameViewerService.exe` process check string present in `GameViewer.exe`.
4. All 5 IPC pipe / mutex / `ServiceMonitor` event identifiers unchanged.
5. Static PE IAT imports intact (`VERSION.dll`, `SHELL32.dll!SHGetKnownFolderPath`, `ADVAPI32.dll!OpenServiceW`).
6. Upstream payload does not ship its own `version.dll`.
7. Neither `GameViewer.exe` nor `GameViewerServer.exe` requires `requireAdministrator`.

If any invariant breaks in a future upstream version, the GitHub Actions workflow blocks the release and automatically opens a diagnostic issue with the compatibility table.
