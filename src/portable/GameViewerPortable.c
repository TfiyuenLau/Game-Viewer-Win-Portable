#include "common.h"

int WINAPI wWinMain(HINSTANCE hInstance, HINSTANCE hPrevInstance, LPWSTR lpCmdLine, int nCmdShow) {
    (void)hInstance;
    (void)hPrevInstance;
    (void)lpCmdLine;
    (void)nCmdShow;

    wchar_t rootDir[MAX_PATH * 2];
    if (!GetOwnDirW(rootDir, _countof(rootDir))) {
        MessageBoxW(NULL, L"Failed to resolve GameViewerPortable directory.", L"GameViewer Portable", MB_OK | MB_ICONERROR);
        return 1;
    }

    wchar_t svcMutex[128], isoMutex[128], noShimMutex[128];
    BuildInstanceMutexNames(rootDir, svcMutex, _countof(svcMutex), isoMutex, _countof(isoMutex), noShimMutex, _countof(noShimMutex));

    /* If portable GameViewerService.exe for THIS folder is already running,
     * activate/pass user args directly to bin\GameViewer.exe without spawning a duplicate server. */
    if (NamedMutexExists(svcMutex)) {
        BOOL runningIso = NamedMutexExists(isoMutex);
        BOOL runningNoShim = NamedMutexExists(noShimMutex);
        wchar_t userArgs[4096];
        ParseCliArgs(NULL, NULL, FALSE, userArgs, _countof(userArgs));

        ConfigurePortableEnv(rootDir, !runningNoShim, runningIso);

        PROCESS_INFORMATION pi;
        if (!SpawnClientProcess(rootDir, userArgs, &pi)) {
            wchar_t msg[512];
            _snwprintf(msg, _countof(msg), L"Failed to launch bin\\GameViewer.exe (error %lu).", GetLastError());
            MessageBoxW(NULL, msg, L"GameViewer Portable", MB_OK | MB_ICONERROR);
            return 1;
        }
        CloseHandle(pi.hThread);
        CloseHandle(pi.hProcess);
        return 0;
    }

    /* Forward all CLI args (including --isolated / --no-shim) to GameViewerService.exe */
    wchar_t allArgs[4096];
    ParseCliArgs(NULL, NULL, TRUE, allArgs, _countof(allArgs));

    wchar_t svcExe[MAX_PATH * 2];
    wchar_t cmdLine[8192];
    _snwprintf(svcExe, _countof(svcExe), L"%s\\GameViewerService.exe", rootDir);

    if (allArgs[0] != L'\0') {
        _snwprintf(cmdLine, _countof(cmdLine), L"\"%s\" %s", svcExe, allArgs);
    } else {
        _snwprintf(cmdLine, _countof(cmdLine), L"\"%s\"", svcExe);
    }

    STARTUPINFOW si;
    PROCESS_INFORMATION pi;
    ZeroMemory(&si, sizeof(si));
    si.cb = sizeof(si);
    ZeroMemory(&pi, sizeof(pi));

    if (!CreateProcessW(svcExe, cmdLine, NULL, NULL, FALSE, 0, NULL, rootDir, &si, &pi)) {
        wchar_t msg[512];
        _snwprintf(
            msg,
            _countof(msg),
            L"Failed to start portable supervisor:\n%s\n\nWin32 Error: %lu",
            svcExe,
            GetLastError()
        );
        MessageBoxW(NULL, msg, L"GameViewer Portable", MB_OK | MB_ICONERROR);
        return 1;
    }

    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    return 0;
}
