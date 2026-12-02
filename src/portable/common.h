#ifndef GV_PORTABLE_COMMON_H
#define GV_PORTABLE_COMMON_H

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <shellapi.h>
#include <stdint.h>
#include <stdio.h>
#include <wchar.h>
#include <wctype.h>

#define GV_LAUNCH_TOKEN L"4B6671A6-B8EA-4597-A9B7-3EFA8575855F"
#define GV_SERVER_INSTANCE_MUTEX L"_GAME_VIEWER_SERVER_INSTANCE_MUTEX_"
#define GV_IPC_READY_MUTEX_BASE L"Global\\GAMEVIEWER-IPC-SERVER-INIT-KEY-E59D03D6-1522-430B-8EEA-35904D724BC7"
#define GV_SERVICE_QUIT_EVENT_BASE L"Global\\Session-390E1176-E8F4-4474-A211-B8BC0511F864"
#define GV_DEFAULT_IPC_SUFFIX L"_PORTABLE"

typedef enum {
    IPC_MODE_OFF = 0,
    IPC_MODE_ON = 1,
    IPC_MODE_AUTO = 2
} IpcIsolateMode;

typedef struct {
    int redirect_paths;      /* 1 = default, 0 = disabled */
    IpcIsolateMode isolate_ipc;
    int keep_server_on_exit; /* 0 = default, 1 = keep running */
} PortableConfig;

static BOOL GetOwnDirW(wchar_t *outDir, DWORD maxChars) {
    DWORD len = GetModuleFileNameW(NULL, outDir, maxChars);
    if (len == 0 || len >= maxChars) return FALSE;
    wchar_t *lastSlash = wcsrchr(outDir, L'\\');
    if (!lastSlash) return FALSE;
    *lastSlash = L'\0';
    return TRUE;
}

static uint64_t HashPathFnv1a64(const wchar_t *path) {
    uint64_t h = 14695981039346656037ULL;
    for (const wchar_t *p = path; *p; ++p) {
        wchar_t c = towlower(*p);
        if (c == L'/') c = L'\\';
        h ^= (uint64_t)(uint16_t)c;
        h *= 1099511628211ULL;
    }
    return h;
}

static void BuildInstanceMutexNames(
    const wchar_t *rootDir,
    wchar_t *svcMutex, size_t svcLen,
    wchar_t *isoMutex, size_t isoLen,
    wchar_t *noShimMutex, size_t noShimLen
) {
    uint64_t h = HashPathFnv1a64(rootDir);
    if (svcMutex) _snwprintf(svcMutex, svcLen, L"Local\\GV_PORTABLE_SVC_%016llX", (unsigned long long)h);
    if (isoMutex) _snwprintf(isoMutex, isoLen, L"Local\\GV_PORTABLE_ISO_%016llX", (unsigned long long)h);
    if (noShimMutex) _snwprintf(noShimMutex, noShimLen, L"Local\\GV_PORTABLE_NOSHIM_%016llX", (unsigned long long)h);
}

static BOOL NamedMutexExists(const wchar_t *name) {
    SetLastError(0);
    HANDLE h = OpenMutexW(SYNCHRONIZE, FALSE, name);
    if (h != NULL) {
        CloseHandle(h);
        return TRUE;
    }
    DWORD err = GetLastError();
    return (err == ERROR_ACCESS_DENIED);
}

static inline BOOL NamedEventExists(const wchar_t *name) {
    SetLastError(0);
    HANDLE h = OpenEventW(SYNCHRONIZE, FALSE, name);
    if (h != NULL) {
        CloseHandle(h);
        return TRUE;
    }
    DWORD err = GetLastError();
    return (err == ERROR_ACCESS_DENIED);
}

static inline void ReadPortableConfig(const wchar_t *rootDir, PortableConfig *cfg) {
    cfg->redirect_paths = 1;
    cfg->isolate_ipc = IPC_MODE_AUTO;
    cfg->keep_server_on_exit = 0;

    wchar_t iniPath[MAX_PATH * 2];
    _snwprintf(iniPath, _countof(iniPath), L"%s\\portable.ini", rootDir);

    wchar_t buf[64];
    GetPrivateProfileStringW(L"Portable", L"redirect_paths", L"1", buf, _countof(buf), iniPath);
    if (_wcsicmp(buf, L"0") == 0 || _wcsicmp(buf, L"false") == 0 || _wcsicmp(buf, L"no") == 0) {
        cfg->redirect_paths = 0;
    } else {
        cfg->redirect_paths = 1;
    }

    GetPrivateProfileStringW(L"Portable", L"isolate_ipc", L"auto", buf, _countof(buf), iniPath);
    if (_wcsicmp(buf, L"1") == 0 || _wcsicmp(buf, L"true") == 0 || _wcsicmp(buf, L"yes") == 0) {
        cfg->isolate_ipc = IPC_MODE_ON;
    } else if (_wcsicmp(buf, L"0") == 0 || _wcsicmp(buf, L"false") == 0 || _wcsicmp(buf, L"no") == 0) {
        cfg->isolate_ipc = IPC_MODE_OFF;
    } else {
        cfg->isolate_ipc = IPC_MODE_AUTO;
    }

    GetPrivateProfileStringW(L"Portable", L"keep_server_on_exit", L"0", buf, _countof(buf), iniPath);
    if (_wcsicmp(buf, L"1") == 0 || _wcsicmp(buf, L"true") == 0 || _wcsicmp(buf, L"yes") == 0) {
        cfg->keep_server_on_exit = 1;
    } else {
        cfg->keep_server_on_exit = 0;
    }
}

static void AppendQuotedArg(wchar_t *dst, size_t dstCap, const wchar_t *arg) {
    size_t cur = wcslen(dst);
    if (cur + 4 >= dstCap) return;
    if (cur > 0) {
        dst[cur++] = L' ';
        dst[cur] = L'\0';
    }
    BOOL needQuotes = (arg[0] == L'\0');
    for (const wchar_t *p = arg; *p; ++p) {
        if (*p == L' ' || *p == L'\t' || *p == L'"') {
            needQuotes = TRUE;
            break;
        }
    }
    if (!needQuotes) {
        wcsncat(dst, arg, dstCap - cur - 1);
        return;
    }
    if (cur + 2 < dstCap) {
        dst[cur++] = L'"';
        dst[cur] = L'\0';
    }
    for (const wchar_t *p = arg; *p && cur + 3 < dstCap; ++p) {
        if (*p == L'"') {
            dst[cur++] = L'\\';
            dst[cur++] = L'"';
        } else {
            dst[cur++] = *p;
        }
    }
    if (cur + 2 < dstCap) {
        dst[cur++] = L'"';
        dst[cur] = L'\0';
    }
}

/* Parse current process argv, extracting portable flags and building forwarded args.
 * If keepPortableFlags is TRUE, --isolated and --no-shim are also preserved in outArgs. */
static void ParseCliArgs(
    BOOL *outForceIsolated,
    BOOL *outNoShim,
    BOOL keepPortableFlags,
    wchar_t *outArgs,
    size_t outArgsCap
) {
    if (outForceIsolated) *outForceIsolated = FALSE;
    if (outNoShim) *outNoShim = FALSE;
    if (outArgs && outArgsCap > 0) outArgs[0] = L'\0';

    int argc = 0;
    LPWSTR *argv = CommandLineToArgvW(GetCommandLineW(), &argc);
    if (!argv) return;

    for (int i = 1; i < argc; ++i) {
        BOOL isPortableFlag = FALSE;
        if (_wcsicmp(argv[i], L"--isolated") == 0) {
            if (outForceIsolated) *outForceIsolated = TRUE;
            isPortableFlag = TRUE;
        } else if (_wcsicmp(argv[i], L"--no-shim") == 0) {
            if (outNoShim) *outNoShim = TRUE;
            isPortableFlag = TRUE;
        }
        if ((!isPortableFlag || keepPortableFlags) && outArgs) {
            AppendQuotedArg(outArgs, outArgsCap, argv[i]);
        }
    }
    LocalFree(argv);
}

static void ConfigurePortableEnv(const wchar_t *rootDir, BOOL redirectPaths, BOOL isolateIpc) {
    SetEnvironmentVariableW(L"GV_PORTABLE_ROOT", rootDir);
    SetEnvironmentVariableW(L"GV_PORTABLE_REDIRECT", redirectPaths ? L"1" : L"0");
    if (isolateIpc) {
        SetEnvironmentVariableW(L"GV_PORTABLE_IPC_SUFFIX", GV_DEFAULT_IPC_SUFFIX);
    } else {
        SetEnvironmentVariableW(L"GV_PORTABLE_IPC_SUFFIX", NULL);
    }
}

static BOOL SpawnClientProcess(
    const wchar_t *rootDir,
    const wchar_t *extraUserArgs,
    PROCESS_INFORMATION *outPi
) {
    wchar_t binDir[MAX_PATH * 2];
    wchar_t clientExe[MAX_PATH * 2];
    wchar_t cmdLine[8192];

    _snwprintf(binDir, _countof(binDir), L"%s\\bin", rootDir);
    _snwprintf(clientExe, _countof(clientExe), L"%s\\bin\\GameViewer.exe", rootDir);

    if (extraUserArgs && extraUserArgs[0] != L'\0') {
        _snwprintf(cmdLine, _countof(cmdLine), L"\"%s\" %s %s", clientExe, GV_LAUNCH_TOKEN, extraUserArgs);
    } else {
        _snwprintf(cmdLine, _countof(cmdLine), L"\"%s\" %s", clientExe, GV_LAUNCH_TOKEN);
    }

    STARTUPINFOW si;
    ZeroMemory(&si, sizeof(si));
    si.cb = sizeof(si);
    ZeroMemory(outPi, sizeof(*outPi));

    return CreateProcessW(
        clientExe,
        cmdLine,
        NULL,
        NULL,
        FALSE,
        0,
        NULL,
        binDir,
        &si,
        outPi
    );
}

#endif /* GV_PORTABLE_COMMON_H */
