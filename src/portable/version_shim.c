#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <winsvc.h>
#include <stdint.h>
#include <wchar.h>

/* Known Folder GUIDs */
static const GUID kFolderIdProgramData = {
    0x62AB5D82, 0xFDC1, 0x4DC3, { 0xA9, 0xDD, 0x07, 0x0D, 0x1D, 0x49, 0x5D, 0x97 }
};
static const GUID kFolderIdLocalAppData = {
    0xF1B32785, 0x6FBA, 0x4FCF, { 0x9D, 0x55, 0x7B, 0x8E, 0x7F, 0x15, 0x70, 0x91 }
};

/* Configuration captured in DllMain (pure Win32, loader-lock safe) */
static wchar_t g_portableRoot[MAX_PATH * 2];
static wchar_t g_programDataDir[MAX_PATH * 2];
static wchar_t g_localAppDataDir[MAX_PATH * 2];
static wchar_t g_ipcSuffix[64];
static int g_redirectPaths = 0;

/* Function pointer types */
typedef HRESULT (WINAPI *PFN_SHGetKnownFolderPath)(const GUID *rfid, DWORD dwFlags, HANDLE hToken, PWSTR *ppszPath);
typedef LPVOID  (WINAPI *PFN_CoTaskMemAlloc)(SIZE_T cb);
typedef HANDLE  (WINAPI *PFN_CreateMutexW)(LPSECURITY_ATTRIBUTES, BOOL, LPCWSTR);
typedef HANDLE  (WINAPI *PFN_CreateMutexExW)(LPSECURITY_ATTRIBUTES, LPCWSTR, DWORD, DWORD);
typedef HANDLE  (WINAPI *PFN_OpenMutexW)(DWORD, BOOL, LPCWSTR);
typedef HANDLE  (WINAPI *PFN_CreateNamedPipeW)(LPCWSTR, DWORD, DWORD, DWORD, DWORD, DWORD, DWORD, LPSECURITY_ATTRIBUTES);
typedef HANDLE  (WINAPI *PFN_CreateFileW)(LPCWSTR, DWORD, DWORD, LPSECURITY_ATTRIBUTES, DWORD, DWORD, HANDLE);
typedef BOOL    (WINAPI *PFN_WaitNamedPipeW)(LPCWSTR, DWORD);
typedef HANDLE  (WINAPI *PFN_OpenEventW)(DWORD, BOOL, LPCWSTR);
typedef HANDLE  (WINAPI *PFN_CreateEventW)(LPSECURITY_ATTRIBUTES, BOOL, BOOL, LPCWSTR);
typedef SC_HANDLE (WINAPI *PFN_OpenServiceW)(SC_HANDLE, LPCWSTR, DWORD);

static PFN_SHGetKnownFolderPath g_origSHGetKnownFolderPath = NULL;
static PFN_CoTaskMemAlloc       g_pfnCoTaskMemAlloc = NULL;
static PFN_CreateMutexW         g_origCreateMutexW = NULL;
static PFN_CreateMutexExW       g_origCreateMutexExW = NULL;
static PFN_OpenMutexW           g_origOpenMutexW = NULL;
static PFN_CreateNamedPipeW     g_origCreateNamedPipeW = NULL;
static PFN_CreateFileW          g_origCreateFileW = NULL;
static PFN_WaitNamedPipeW       g_origWaitNamedPipeW = NULL;
static PFN_OpenEventW           g_origOpenEventW = NULL;
static PFN_CreateEventW         g_origCreateEventW = NULL;
static PFN_OpenServiceW         g_origOpenServiceW = NULL;

static int AsciiStrICmp(const char *a, const char *b) {
    while (*a && *b) {
        char ca = (*a >= 'A' && *a <= 'Z') ? (char)(*a + 32) : *a;
        char cb = (*b >= 'A' && *b <= 'Z') ? (char)(*b + 32) : *b;
        if (ca != cb) return (unsigned char)ca - (unsigned char)cb;
        ++a;
        ++b;
    }
    return (unsigned char)*a - (unsigned char)*b;
}

static int AsciiStrCmp(const char *a, const char *b) {
    while (*a && *b && *a == *b) {
        ++a;
        ++b;
    }
    return (unsigned char)*a - (unsigned char)*b;
}

static int WideStrICmp(const wchar_t *a, const wchar_t *b) {
    while (*a && *b) {
        wchar_t ca = (*a >= L'A' && *a <= L'Z') ? (wchar_t)(*a + 32) : *a;
        wchar_t cb = (*b >= L'A' && *b <= L'Z') ? (wchar_t)(*b + 32) : *b;
        if (ca != cb) return (int)ca - (int)cb;
        ++a;
        ++b;
    }
    return (int)*a - (int)*b;
}

static size_t WideStrLen(const wchar_t *s) {
    size_t n = 0;
    while (s[n]) ++n;
    return n;
}

static void WideStrCopy(wchar_t *dst, size_t dstCap, const wchar_t *src) {
    if (dstCap == 0) return;
    size_t i = 0;
    while (src[i] && i + 1 < dstCap) {
        dst[i] = src[i];
        ++i;
    }
    dst[i] = L'\0';
}

static void WideStrCat(wchar_t *dst, size_t dstCap, const wchar_t *src) {
    size_t cur = WideStrLen(dst);
    if (cur >= dstCap) return;
    WideStrCopy(dst + cur, dstCap - cur, src);
}

static BOOL GuidEquals(const GUID *a, const GUID *b) {
    if (!a || !b) return FALSE;
    const uint8_t *pa = (const uint8_t *)a;
    const uint8_t *pb = (const uint8_t *)b;
    for (size_t i = 0; i < sizeof(GUID); ++i) {
        if (pa[i] != pb[i]) return FALSE;
    }
    return TRUE;
}

static PFN_CoTaskMemAlloc ResolveCoTaskMemAlloc(void) {
    PFN_CoTaskMemAlloc fn = g_pfnCoTaskMemAlloc;
    if (fn) return fn;
    HMODULE hOle32 = GetModuleHandleW(L"ole32.dll");
    if (!hOle32) {
        hOle32 = LoadLibraryW(L"ole32.dll");
    }
    if (hOle32) {
        fn = (PFN_CoTaskMemAlloc)(void *)GetProcAddress(hOle32, "CoTaskMemAlloc");
        if (fn) g_pfnCoTaskMemAlloc = fn;
    }
    return fn;
}

static HRESULT WINAPI Hook_SHGetKnownFolderPath(
    const GUID *rfid,
    DWORD dwFlags,
    HANDLE hToken,
    PWSTR *ppszPath
) {
    if (g_redirectPaths && rfid && ppszPath) {
        const wchar_t *target = NULL;
        if (GuidEquals(rfid, &kFolderIdProgramData)) {
            target = g_programDataDir;
        } else if (GuidEquals(rfid, &kFolderIdLocalAppData)) {
            target = g_localAppDataDir;
        }
        if (target && target[0] != L'\0') {
            PFN_CoTaskMemAlloc allocFn = ResolveCoTaskMemAlloc();
            if (allocFn) {
                CreateDirectoryW(target, NULL);
                size_t len = WideStrLen(target);
                size_t bytes = (len + 1) * sizeof(wchar_t);
                PWSTR buf = (PWSTR)allocFn(bytes);
                if (!buf) {
                    *ppszPath = NULL;
                    return E_OUTOFMEMORY;
                }
                for (size_t i = 0; i <= len; ++i) {
                    buf[i] = target[i];
                }
                *ppszPath = buf;
                return S_OK;
            }
        }
    }
    if (g_origSHGetKnownFolderPath) {
        return g_origSHGetKnownFolderPath(rfid, dwFlags, hToken, ppszPath);
    }
    return E_FAIL;
}

/* Rewrites ONLY the exact GameViewer IPC/mutex/event object names when GV_PORTABLE_IPC_SUFFIX is set */
static LPCWSTR RewriteIpcName(LPCWSTR name, wchar_t *buf, size_t bufCap) {
    if (!name || !name[0] || !g_ipcSuffix[0]) return name;

    /* Fast rejection for unrelated file/object names */
    wchar_t c0 = name[0];
    if (c0 != L'_' && c0 != L'G' && c0 != L'g' && c0 != L'\\' && c0 != L'u' && c0 != L'U') {
        return name;
    }

    static const wchar_t *kTargets[] = {
        L"_GAME_VIEWER_SERVER_INSTANCE_MUTEX_",
        L"Global\\GAMEVIEWER-IPC-SERVER-INIT-KEY-E59D03D6-1522-430B-8EEA-35904D724BC7",
        L"Global\\Session-390E1176-E8F4-4474-A211-B8BC0511F864",
        L"\\\\.\\pipe\\Global\\GAMEVIEWER-IPC-SERVER-8C83A13E-D2C4-450C-B69E-6427B73FBD7B",
        L"uu-guest-122D7478-9128-43AF-AB6E-9350D31F436D",
        L"\\\\.\\pipe\\uu-guest-122D7478-9128-43AF-AB6E-9350D31F436D"
    };

    for (size_t i = 0; i < sizeof(kTargets) / sizeof(kTargets[0]); ++i) {
        if (WideStrICmp(name, kTargets[i]) == 0) {
            WideStrCopy(buf, bufCap, name);
            WideStrCat(buf, bufCap, g_ipcSuffix);
            return buf;
        }
    }
    return name;
}

static HANDLE WINAPI Hook_CreateMutexW(
    LPSECURITY_ATTRIBUTES lpMutexAttributes,
    BOOL bInitialOwner,
    LPCWSTR lpName
) {
    wchar_t buf[256];
    LPCWSTR mapped = RewriteIpcName(lpName, buf, 256);
    PFN_CreateMutexW fn = g_origCreateMutexW ? g_origCreateMutexW : CreateMutexW;
    return fn(lpMutexAttributes, bInitialOwner, mapped);
}

static HANDLE WINAPI Hook_CreateMutexExW(
    LPSECURITY_ATTRIBUTES lpMutexAttributes,
    LPCWSTR lpName,
    DWORD dwFlags,
    DWORD dwDesiredAccess
) {
    wchar_t buf[256];
    LPCWSTR mapped = RewriteIpcName(lpName, buf, 256);
    PFN_CreateMutexExW fn = g_origCreateMutexExW ? g_origCreateMutexExW : CreateMutexExW;
    return fn(lpMutexAttributes, mapped, dwFlags, dwDesiredAccess);
}

static HANDLE WINAPI Hook_OpenMutexW(
    DWORD dwDesiredAccess,
    BOOL bInheritHandle,
    LPCWSTR lpName
) {
    wchar_t buf[256];
    LPCWSTR mapped = RewriteIpcName(lpName, buf, 256);
    PFN_OpenMutexW fn = g_origOpenMutexW ? g_origOpenMutexW : OpenMutexW;
    return fn(dwDesiredAccess, bInheritHandle, mapped);
}

static HANDLE WINAPI Hook_CreateNamedPipeW(
    LPCWSTR lpName,
    DWORD dwOpenMode,
    DWORD dwPipeMode,
    DWORD nMaxInstances,
    DWORD nOutBufferSize,
    DWORD nInBufferSize,
    DWORD nDefaultTimeOut,
    LPSECURITY_ATTRIBUTES lpSecurityAttributes
) {
    wchar_t buf[256];
    LPCWSTR mapped = RewriteIpcName(lpName, buf, 256);
    PFN_CreateNamedPipeW fn = g_origCreateNamedPipeW ? g_origCreateNamedPipeW : CreateNamedPipeW;
    return fn(mapped, dwOpenMode, dwPipeMode, nMaxInstances, nOutBufferSize, nInBufferSize, nDefaultTimeOut, lpSecurityAttributes);
}

static HANDLE WINAPI Hook_CreateFileW(
    LPCWSTR lpFileName,
    DWORD dwDesiredAccess,
    DWORD dwShareMode,
    LPSECURITY_ATTRIBUTES lpSecurityAttributes,
    DWORD dwCreationDisposition,
    DWORD dwFlagsAndAttributes,
    HANDLE hTemplateFile
) {
    wchar_t buf[256];
    LPCWSTR mapped = RewriteIpcName(lpFileName, buf, 256);
    PFN_CreateFileW fn = g_origCreateFileW ? g_origCreateFileW : CreateFileW;
    return fn(mapped, dwDesiredAccess, dwShareMode, lpSecurityAttributes, dwCreationDisposition, dwFlagsAndAttributes, hTemplateFile);
}

static BOOL WINAPI Hook_WaitNamedPipeW(LPCWSTR lpNamedPipeName, DWORD nTimeOut) {
    wchar_t buf[256];
    LPCWSTR mapped = RewriteIpcName(lpNamedPipeName, buf, 256);
    PFN_WaitNamedPipeW fn = g_origWaitNamedPipeW ? g_origWaitNamedPipeW : WaitNamedPipeW;
    return fn(mapped, nTimeOut);
}

static HANDLE WINAPI Hook_OpenEventW(DWORD dwDesiredAccess, BOOL bInheritHandle, LPCWSTR lpName) {
    wchar_t buf[256];
    LPCWSTR mapped = RewriteIpcName(lpName, buf, 256);
    PFN_OpenEventW fn = g_origOpenEventW ? g_origOpenEventW : OpenEventW;
    return fn(dwDesiredAccess, bInheritHandle, mapped);
}

static HANDLE WINAPI Hook_CreateEventW(
    LPSECURITY_ATTRIBUTES lpEventAttributes,
    BOOL bManualReset,
    BOOL bInitialState,
    LPCWSTR lpName
) {
    wchar_t buf[256];
    LPCWSTR mapped = RewriteIpcName(lpName, buf, 256);
    PFN_CreateEventW fn = g_origCreateEventW ? g_origCreateEventW : CreateEventW;
    return fn(lpEventAttributes, bManualReset, bInitialState, mapped);
}

/* Prevents portable bin\GameViewer.exe from sending SCM control codes (133) to an installed host GameViewerService */
static SC_HANDLE WINAPI Hook_OpenServiceW(SC_HANDLE hSCManager, LPCWSTR lpServiceName, DWORD dwDesiredAccess) {
    if (lpServiceName && WideStrICmp(lpServiceName, L"GameViewerService") == 0) {
        SetLastError(ERROR_SERVICE_DOES_NOT_EXIST);
        return NULL;
    }
    if (g_origOpenServiceW) {
        return g_origOpenServiceW(hSCManager, lpServiceName, dwDesiredAccess);
    }
    SetLastError(ERROR_SERVICE_DOES_NOT_EXIST);
    return NULL;
}

/* Clean in-process PE IAT patcher for a single loaded module */
static void PatchModuleIat(
    HMODULE hMod,
    const char *targetDll,
    const char *targetFunc,
    void *hookFunc,
    void **outOrigFunc
) {
    if (!hMod) return;
    uint8_t *base = (uint8_t *)hMod;
    IMAGE_DOS_HEADER *dos = (IMAGE_DOS_HEADER *)base;
    if (dos->e_magic != IMAGE_DOS_SIGNATURE) return;

    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(base + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE) return;

    IMAGE_DATA_DIRECTORY impDir = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
    if (impDir.VirtualAddress == 0 || impDir.Size == 0) return;

    IMAGE_IMPORT_DESCRIPTOR *desc = (IMAGE_IMPORT_DESCRIPTOR *)(base + impDir.VirtualAddress);
    for (; desc->Name != 0; ++desc) {
        const char *dllName = (const char *)(base + desc->Name);
        if (AsciiStrICmp(dllName, targetDll) != 0) continue;

        IMAGE_THUNK_DATA *origThunk = desc->OriginalFirstThunk
            ? (IMAGE_THUNK_DATA *)(base + desc->OriginalFirstThunk)
            : (IMAGE_THUNK_DATA *)(base + desc->FirstThunk);
        IMAGE_THUNK_DATA *iatThunk = (IMAGE_THUNK_DATA *)(base + desc->FirstThunk);

        for (; origThunk->u1.AddressOfData != 0; ++origThunk, ++iatThunk) {
            if (IMAGE_SNAP_BY_ORDINAL(origThunk->u1.Ordinal)) continue;
            IMAGE_IMPORT_BY_NAME *impByName = (IMAGE_IMPORT_BY_NAME *)(base + origThunk->u1.AddressOfData);
            if (AsciiStrCmp((const char *)impByName->Name, targetFunc) != 0) continue;

            void *currentPtr = (void *)(uintptr_t)iatThunk->u1.Function;
            if (currentPtr == hookFunc) return;

            if (outOrigFunc && *outOrigFunc == NULL) {
                *outOrigFunc = currentPtr;
            }

            DWORD oldProt = 0;
            if (VirtualProtect(&iatThunk->u1.Function, sizeof(iatThunk->u1.Function), PAGE_READWRITE, &oldProt)) {
                iatThunk->u1.Function = (ULONGLONG)(uintptr_t)hookFunc;
                VirtualProtect(&iatThunk->u1.Function, sizeof(iatThunk->u1.Function), oldProt, &oldProt);
            }
            return;
        }
    }
}

static void InstallHooksForModule(HMODULE hMod) {
    if (!hMod) return;
    /* Always prevent portable processes from interacting with a host-installed GameViewerService via SCM */
    PatchModuleIat(
        hMod,
        "ADVAPI32.dll",
        "OpenServiceW",
        (void *)Hook_OpenServiceW,
        (void **)&g_origOpenServiceW
    );
    if (g_redirectPaths) {
        PatchModuleIat(
            hMod,
            "SHELL32.dll",
            "SHGetKnownFolderPath",
            (void *)Hook_SHGetKnownFolderPath,
            (void **)&g_origSHGetKnownFolderPath
        );
    }
    if (g_ipcSuffix[0] != L'\0') {
        PatchModuleIat(hMod, "KERNEL32.dll", "CreateMutexW",     (void *)Hook_CreateMutexW,     (void **)&g_origCreateMutexW);
        PatchModuleIat(hMod, "KERNEL32.dll", "CreateMutexExW",   (void *)Hook_CreateMutexExW,   (void **)&g_origCreateMutexExW);
        PatchModuleIat(hMod, "KERNEL32.dll", "OpenMutexW",       (void *)Hook_OpenMutexW,       (void **)&g_origOpenMutexW);
        PatchModuleIat(hMod, "KERNEL32.dll", "CreateNamedPipeW", (void *)Hook_CreateNamedPipeW, (void **)&g_origCreateNamedPipeW);
        PatchModuleIat(hMod, "KERNEL32.dll", "CreateFileW",      (void *)Hook_CreateFileW,      (void **)&g_origCreateFileW);
        PatchModuleIat(hMod, "KERNEL32.dll", "WaitNamedPipeW",   (void *)Hook_WaitNamedPipeW,   (void **)&g_origWaitNamedPipeW);
        PatchModuleIat(hMod, "KERNEL32.dll", "OpenEventW",       (void *)Hook_OpenEventW,       (void **)&g_origOpenEventW);
        PatchModuleIat(hMod, "KERNEL32.dll", "CreateEventW",     (void *)Hook_CreateEventW,     (void **)&g_origCreateEventW);
    }
}

static void InitPortableShim(void) {
    DWORD rootLen = GetEnvironmentVariableW(L"GV_PORTABLE_ROOT", g_portableRoot, (DWORD)(sizeof(g_portableRoot) / sizeof(wchar_t)));
    if (rootLen == 0 || rootLen >= (sizeof(g_portableRoot) / sizeof(wchar_t))) {
        return; /* Not launched in portable mode -> pure passthrough */
    }

    /* Trim trailing slashes */
    while (rootLen > 1 && (g_portableRoot[rootLen - 1] == L'\\' || g_portableRoot[rootLen - 1] == L'/')) {
        g_portableRoot[--rootLen] = L'\0';
    }

    WideStrCopy(g_programDataDir, sizeof(g_programDataDir) / sizeof(wchar_t), g_portableRoot);
    WideStrCat(g_programDataDir, sizeof(g_programDataDir) / sizeof(wchar_t), L"\\Data\\ProgramData");

    WideStrCopy(g_localAppDataDir, sizeof(g_localAppDataDir) / sizeof(wchar_t), g_portableRoot);
    WideStrCat(g_localAppDataDir, sizeof(g_localAppDataDir) / sizeof(wchar_t), L"\\Data\\LocalAppData");

    wchar_t redirBuf[16];
    DWORD redirLen = GetEnvironmentVariableW(L"GV_PORTABLE_REDIRECT", redirBuf, 16);
    if (redirLen == 0) {
        g_redirectPaths = 1;
    } else {
        g_redirectPaths = (redirBuf[0] != L'0');
    }

    DWORD sufLen = GetEnvironmentVariableW(L"GV_PORTABLE_IPC_SUFFIX", g_ipcSuffix, (DWORD)(sizeof(g_ipcSuffix) / sizeof(wchar_t)));
    if (sufLen == 0 || sufLen >= (sizeof(g_ipcSuffix) / sizeof(wchar_t))) {
        g_ipcSuffix[0] = L'\0';
    }

    /* Patch main EXE and already-loaded Qt5 modules (static imports of GameViewer.exe) */
    InstallHooksForModule(GetModuleHandleW(NULL));
    InstallHooksForModule(GetModuleHandleW(L"Qt5Core.dll"));
    InstallHooksForModule(GetModuleHandleW(L"Qt5Network.dll"));
}

BOOL WINAPI DllMain(HINSTANCE hinstDLL, DWORD fdwReason, LPVOID lpvReserved) {
    (void)lpvReserved;
    if (fdwReason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(hinstDLL);
        InitPortableShim();
    }
    return TRUE;
}
