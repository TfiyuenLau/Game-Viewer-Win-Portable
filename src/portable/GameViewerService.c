#include "common.h"
#include <tlhelp32.h>
#include <stdarg.h>

static FILE *g_logFile = NULL;

static void LogOpen(const wchar_t *rootDir) {
    wchar_t logPath[MAX_PATH * 2];
    _snwprintf(logPath, _countof(logPath), L"%s\\log\\portable-supervisor.log", rootDir);
    g_logFile = _wfopen(logPath, L"a, ccs=UTF-8");
}

static void LogLine(const wchar_t *fmt, ...) {
    if (!g_logFile) return;
    SYSTEMTIME st;
    GetLocalTime(&st);
    fwprintf(
        g_logFile,
        L"[%04u-%02u-%02u %02u:%02u:%02u.%03u] ",
        st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute, st.wSecond, st.wMilliseconds
    );
    va_list ap;
    va_start(ap, fmt);
    vfwprintf(g_logFile, fmt, ap);
    va_end(ap);
    fputwc(L'\n', g_logFile);
    fflush(g_logFile);
}

static void LogClose(void) {
    if (g_logFile) {
        fclose(g_logFile);
        g_logFile = NULL;
    }
}

static void EnsureDirW(const wchar_t *path) {
    CreateDirectoryW(path, NULL);
}

static void EnsurePortableDirs(const wchar_t *rootDir) {
    wchar_t p[MAX_PATH * 2];
    const wchar_t *subdirs[] = {
        L"Data",
        L"Data\\ProgramData",
        L"Data\\ProgramData\\Netease",
        L"Data\\ProgramData\\Netease\\GameViewer",
        L"Data\\LocalAppData",
        L"Data\\LocalAppData\\GameViewer",
        L"config",
        L"config\\sensor",
        L"log"
    };
    for (size_t i = 0; i < _countof(subdirs); ++i) {
        _snwprintf(p, _countof(p), L"%s\\%s", rootDir, subdirs[i]);
        EnsureDirW(p);
    }
}

static BOOL IsProcessImageRunningW(const wchar_t *exeName) {
    HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snap == INVALID_HANDLE_VALUE) return FALSE;
    PROCESSENTRY32W pe;
    ZeroMemory(&pe, sizeof(pe));
    pe.dwSize = sizeof(pe);
    BOOL found = FALSE;
    if (Process32FirstW(snap, &pe)) {
        do {
            if (_wcsicmp(pe.szExeFile, exeName) == 0) {
                found = TRUE;
                break;
            }
        } while (Process32NextW(snap, &pe));
    }
    CloseHandle(snap);
    return found;
}

static BOOL DetectExternalGameViewerServer(const wchar_t **outReason) {
    if (NamedEventExists(GV_SERVICE_QUIT_EVENT_BASE)) {
        if (outReason) *outReason = L"external_service_quit_event";
        return TRUE;
    }
    if (NamedMutexExists(GV_SERVER_INSTANCE_MUTEX)) {
        if (outReason) *outReason = L"external_server_mutex";
        return TRUE;
    }
    if (NamedMutexExists(GV_IPC_READY_MUTEX_BASE)) {
        if (outReason) *outReason = L"external_ipc_ready_mutex";
        return TRUE;
    }
    if (IsProcessImageRunningW(L"GameViewerServer.exe")) {
        if (outReason) *outReason = L"external_server_process";
        return TRUE;
    }
    if (outReason) *outReason = L"none";
    return FALSE;
}

int WINAPI wWinMain(HINSTANCE hInstance, HINSTANCE hPrevInstance, LPWSTR lpCmdLine, int nCmdShow) {
    (void)hInstance;
    (void)hPrevInstance;
    (void)lpCmdLine;
    (void)nCmdShow;

    wchar_t rootDir[MAX_PATH * 2];
    if (!GetOwnDirW(rootDir, _countof(rootDir))) {
        MessageBoxW(NULL, L"Failed to resolve portable root directory.", L"GameViewer Portable", MB_OK | MB_ICONERROR);
        return 1;
    }

    PortableConfig cfg;
    ReadPortableConfig(rootDir, &cfg);

    BOOL cliIsolated = FALSE;
    BOOL cliNoShim = FALSE;
    wchar_t userArgs[4096];
    ParseCliArgs(&cliIsolated, &cliNoShim, FALSE, userArgs, _countof(userArgs));

    wchar_t svcMutexName[128], isoMutexName[128], noShimMutexName[128];
    BuildInstanceMutexNames(
        rootDir,
        svcMutexName, _countof(svcMutexName),
        isoMutexName, _countof(isoMutexName),
        noShimMutexName, _countof(noShimMutexName)
    );

    HANDLE hSvcMutex = CreateMutexW(NULL, TRUE, svcMutexName);
    if (hSvcMutex && GetLastError() == ERROR_ALREADY_EXISTS) {
        /* Another portable supervisor for THIS directory is already active.
         * Activate/forward user args to the running client cleanly. */
        CloseHandle(hSvcMutex);
        BOOL runningIso = NamedMutexExists(isoMutexName);
        BOOL runningNoShim = NamedMutexExists(noShimMutexName);
        ConfigurePortableEnv(rootDir, !runningNoShim, runningIso);

        PROCESS_INFORMATION pi;
        if (SpawnClientProcess(rootDir, userArgs, &pi)) {
            CloseHandle(pi.hThread);
            CloseHandle(pi.hProcess);
            return 0;
        }
        return 1;
    }

    EnsurePortableDirs(rootDir);
    LogOpen(rootDir);

    BOOL redirectPaths = cfg.redirect_paths && !cliNoShim;
    BOOL isolateIpc = FALSE;
    const wchar_t *isoReason = L"disabled";

    if (cliIsolated) {
        isolateIpc = TRUE;
        isoReason = L"cli_flag";
    } else if (cfg.isolate_ipc == IPC_MODE_ON) {
        isolateIpc = TRUE;
        isoReason = L"ini_enabled";
    } else if (cfg.isolate_ipc == IPC_MODE_AUTO) {
        if (DetectExternalGameViewerServer(&isoReason)) {
            isolateIpc = TRUE;
        } else {
            isolateIpc = FALSE;
            isoReason = L"auto_clean";
        }
    } else {
        isolateIpc = FALSE;
        isoReason = L"ini_disabled";
    }

    HANDLE hIsoMutex = NULL;
    HANDLE hNoShimMutex = NULL;
    if (isolateIpc) {
        hIsoMutex = CreateMutexW(NULL, TRUE, isoMutexName);
    }
    if (!redirectPaths) {
        hNoShimMutex = CreateMutexW(NULL, TRUE, noShimMutexName);
    }

    ConfigurePortableEnv(rootDir, redirectPaths, isolateIpc);

    LogLine(
        L"Supervisor started pid=%lu root=\"%s\" redirect=%d isolate=%d reason=%s keep_server=%d",
        GetCurrentProcessId(),
        rootDir,
        redirectPaths ? 1 : 0,
        isolateIpc ? 1 : 0,
        isoReason,
        cfg.keep_server_on_exit
    );

    /* Create the ServiceMonitor keep-alive / graceful-quit event expected by GameViewerServer.exe.
     * GameViewerServer.exe opens Global\Session-390E1176-E8F4-4474-A211-B8BC0511F864 (plus suffix when isolated);
     * if missing, ServiceMonitor triggers onServiceQuit() and exits cleanly! Signaling it requests clean server exit. */
    wchar_t quitEventName[256];
    if (isolateIpc) {
        _snwprintf(quitEventName, _countof(quitEventName), L"%s%s", GV_SERVICE_QUIT_EVENT_BASE, GV_DEFAULT_IPC_SUFFIX);
    } else {
        _snwprintf(quitEventName, _countof(quitEventName), L"%s", GV_SERVICE_QUIT_EVENT_BASE);
    }
    HANDLE hQuitEvent = CreateEventW(NULL, TRUE, FALSE, quitEventName);
    if (!hQuitEvent) {
        LogLine(L"Warning: CreateEventW(%s) failed err=%lu", quitEventName, GetLastError());
    } else {
        ResetEvent(hQuitEvent);
        LogLine(L"Created ServiceMonitor event (%s)", quitEventName);
    }

    /* Create Job Object to guarantee leak-free cleanup on exit (unless keep_server_on_exit=1) */
    HANDLE hJob = NULL;
    if (!cfg.keep_server_on_exit) {
        hJob = CreateJobObjectW(NULL, NULL);
        if (hJob) {
            JOBOBJECT_EXTENDED_LIMIT_INFORMATION jeli;
            ZeroMemory(&jeli, sizeof(jeli));
            jeli.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
            if (!SetInformationJobObject(hJob, JobObjectExtendedLimitInformation, &jeli, sizeof(jeli))) {
                LogLine(L"Warning: SetInformationJobObject failed err=%lu", GetLastError());
                CloseHandle(hJob);
                hJob = NULL;
            }
        }
    }

    /* Spawn bin\GameViewerServer.exe (zero args, CREATE_NO_WINDOW, working dir bin\) */
    wchar_t binDir[MAX_PATH * 2];
    wchar_t serverExe[MAX_PATH * 2];
    wchar_t serverCmd[MAX_PATH * 2 + 8];
    _snwprintf(binDir, _countof(binDir), L"%s\\bin", rootDir);
    _snwprintf(serverExe, _countof(serverExe), L"%s\\bin\\GameViewerServer.exe", rootDir);
    _snwprintf(serverCmd, _countof(serverCmd), L"\"%s\"", serverExe);

    STARTUPINFOW siServer;
    PROCESS_INFORMATION piServer;
    ZeroMemory(&siServer, sizeof(siServer));
    siServer.cb = sizeof(siServer);
    ZeroMemory(&piServer, sizeof(piServer));

    if (!CreateProcessW(serverExe, serverCmd, NULL, NULL, FALSE, CREATE_NO_WINDOW, NULL, binDir, &siServer, &piServer)) {
        DWORD err = GetLastError();
        LogLine(L"Error: CreateProcessW(GameViewerServer.exe) failed err=%lu", err);
        wchar_t msg[512];
        _snwprintf(
            msg,
            _countof(msg),
            L"Failed to start GameViewerServer.exe:\n%s\n\nWin32 Error: %lu",
            serverExe,
            err
        );
        MessageBoxW(NULL, msg, L"GameViewer Portable", MB_OK | MB_ICONERROR);
        if (hQuitEvent) CloseHandle(hQuitEvent);
        if (hJob) CloseHandle(hJob);
        if (hIsoMutex) CloseHandle(hIsoMutex);
        if (hNoShimMutex) CloseHandle(hNoShimMutex);
        if (hSvcMutex) CloseHandle(hSvcMutex);
        LogClose();
        return 1;
    }

    LogLine(L"Spawned GameViewerServer.exe pid=%lu", piServer.dwProcessId);
    if (hJob && !AssignProcessToJobObject(hJob, piServer.hProcess)) {
        LogLine(L"Warning: AssignProcessToJobObject(server) failed err=%lu", GetLastError());
    }

    /* Poll up to 10s (100ms interval) for IPC readiness mutex */
    wchar_t readyMutexName[256];
    if (isolateIpc) {
        _snwprintf(readyMutexName, _countof(readyMutexName), L"%s%s", GV_IPC_READY_MUTEX_BASE, GV_DEFAULT_IPC_SUFFIX);
    } else {
        _snwprintf(readyMutexName, _countof(readyMutexName), L"%s", GV_IPC_READY_MUTEX_BASE);
    }

    BOOL serverReady = FALSE;
    DWORD waitedMs = 0;
    const DWORD kPollIntervalMs = 100;
    const DWORD kMaxWaitMs = 10000;

    while (waitedMs < kMaxWaitMs) {
        HANDLE hReady = OpenMutexW(SYNCHRONIZE, FALSE, readyMutexName);
        if (hReady != NULL) {
            CloseHandle(hReady);
            serverReady = TRUE;
            break;
        }
        if (WaitForSingleObject(piServer.hProcess, 0) == WAIT_OBJECT_0) {
            DWORD exitCode = 0;
            GetExitCodeProcess(piServer.hProcess, &exitCode);
            LogLine(L"Error: GameViewerServer.exe exited prematurely code=%lu after %lums", exitCode, waitedMs);
            wchar_t msg[768];
            _snwprintf(
                msg,
                _countof(msg),
                L"GameViewerServer.exe exited prematurely (exit code %lu).\n\n"
                L"If an installed copy of Netease UU Remote is already running on this PC, "
                L"try launching with --isolated or set isolate_ipc=1 in portable.ini.",
                exitCode
            );
            MessageBoxW(NULL, msg, L"GameViewer Portable", MB_OK | MB_ICONERROR);
            CloseHandle(piServer.hThread);
            CloseHandle(piServer.hProcess);
            if (hQuitEvent) CloseHandle(hQuitEvent);
            if (hJob) CloseHandle(hJob);
            if (hIsoMutex) CloseHandle(hIsoMutex);
            if (hNoShimMutex) CloseHandle(hNoShimMutex);
            if (hSvcMutex) CloseHandle(hSvcMutex);
            LogClose();
            return 2;
        }
        Sleep(kPollIntervalMs);
        waitedMs += kPollIntervalMs;
    }

    if (serverReady) {
        LogLine(L"Server IPC readiness mutex detected after %lums (%s)", waitedMs, readyMutexName);
    } else {
        LogLine(L"Warning: Timed out waiting %lums for IPC readiness mutex (%s); continuing client launch", kMaxWaitMs, readyMutexName);
    }

    /* Spawn bin\GameViewer.exe with mandatory launch token + forwarded user args */
    PROCESS_INFORMATION piClient;
    if (!SpawnClientProcess(rootDir, userArgs, &piClient)) {
        DWORD err = GetLastError();
        LogLine(L"Error: CreateProcessW(GameViewer.exe) failed err=%lu", err);
        wchar_t msg[512];
        _snwprintf(msg, _countof(msg), L"Failed to start bin\\GameViewer.exe (Win32 Error: %lu).", err);
        MessageBoxW(NULL, msg, L"GameViewer Portable", MB_OK | MB_ICONERROR);

        if (!cfg.keep_server_on_exit) {
            if (hJob) {
                TerminateJobObject(hJob, 0);
                CloseHandle(hJob);
                hJob = NULL;
            } else {
                TerminateProcess(piServer.hProcess, 0);
            }
        }
        CloseHandle(piServer.hThread);
        CloseHandle(piServer.hProcess);
        if (hQuitEvent) CloseHandle(hQuitEvent);
        if (hIsoMutex) CloseHandle(hIsoMutex);
        if (hNoShimMutex) CloseHandle(hNoShimMutex);
        if (hSvcMutex) CloseHandle(hSvcMutex);
        LogClose();
        return 3;
    }

    LogLine(L"Spawned GameViewer.exe pid=%lu args=\"%s\"", piClient.dwProcessId, userArgs);
    if (hJob && !AssignProcessToJobObject(hJob, piClient.hProcess)) {
        LogLine(L"Warning: AssignProcessToJobObject(client) failed err=%lu", GetLastError());
    }

    /* Wait until the main UI process exits */
    WaitForSingleObject(piClient.hProcess, INFINITE);
    DWORD clientExitCode = 0;
    GetExitCodeProcess(piClient.hProcess, &clientExitCode);
    LogLine(L"GameViewer.exe exited code=%lu", clientExitCode);

    CloseHandle(piClient.hThread);
    CloseHandle(piClient.hProcess);

    /* Clean teardown of GameViewerServer.exe unless keep_server_on_exit=1 */
    if (!cfg.keep_server_on_exit) {
        if (hQuitEvent) {
            SetEvent(hQuitEvent);
            LogLine(L"Signaled ServiceMonitor quit event; waiting for graceful GameViewerServer.exe exit");
        }
        if (WaitForSingleObject(piServer.hProcess, 3000) == WAIT_OBJECT_0) {
            LogLine(L"GameViewerServer.exe exited gracefully");
        } else {
            LogLine(L"GameViewerServer.exe did not exit within 3000ms; terminating via Job Object");
        }
        if (hJob) {
            TerminateJobObject(hJob, 0);
            CloseHandle(hJob);
            hJob = NULL;
        }
        if (WaitForSingleObject(piServer.hProcess, 1000) != WAIT_OBJECT_0) {
            TerminateProcess(piServer.hProcess, 0);
            WaitForSingleObject(piServer.hProcess, 2000);
        }
        LogLine(L"GameViewerServer.exe teardown complete");
    } else {
        LogLine(L"keep_server_on_exit=1; leaving GameViewerServer.exe running");
    }

    CloseHandle(piServer.hThread);
    CloseHandle(piServer.hProcess);
    if (hQuitEvent) CloseHandle(hQuitEvent);
    if (hIsoMutex) CloseHandle(hIsoMutex);
    if (hNoShimMutex) CloseHandle(hNoShimMutex);
    if (hSvcMutex) CloseHandle(hSvcMutex);
    LogClose();
    return (int)clientExitCode;
}
