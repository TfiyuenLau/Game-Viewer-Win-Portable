<#
.SYNOPSIS
    End-to-end verification and smoke test for a built GameViewer Portable ZIP.

.DESCRIPTION
    Tests ZIP hygiene, extracts into a temp directory containing spaces and Chinese characters,
    verifies UTF-8 no-BOM config/docs, asInvoker manifests, NetEase Authenticode signatures,
    bin\version.dll imports/exports + passthrough, launches GameViewerPortable.exe, verifies
    Data\ProgramData redirection and IPC readiness mutex, verifies clean Job Object teardown
    with zero residual portable processes, and confirms host C:\ProgramData and host
    GameViewerService remain untouched.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$ZipPath,
    [int]$WaitSeconds = 12,
    [switch]$SkipGuiProcessCheck
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ZipFullPath = (Resolve-Path $ZipPath).Path
Add-Type -AssemblyName System.IO.Compression.FileSystem

$PeInspectSource = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

public static class PortableSmokePe {
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr LoadLibraryExW(string lpFileName, IntPtr hFile, uint dwFlags);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool FreeLibrary(IntPtr hModule);

    [DllImport("kernel32.dll", CharSet = CharSet.Ansi, SetLastError = true)]
    private static extern IntPtr GetProcAddress(IntPtr hModule, string procName);

    [UnmanagedFunctionPointer(CallingConvention.Winapi, CharSet = CharSet.Unicode)]
    private delegate uint GetFileVersionInfoSizeWDelegate(string lptstrFilename, out uint lpdwHandle);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr OpenMutexW(uint dwDesiredAccess, bool bInheritHandle, string lpName);

    [DllImport("kernel32.dll")]
    private static extern bool CloseHandle(IntPtr hObject);

    public static bool MutexExists(string name) {
        IntPtr h = OpenMutexW(0x00100000u, false, name);
        if (h != IntPtr.Zero) {
            CloseHandle(h);
            return true;
        }
        return Marshal.GetLastWin32Error() == 5;
    }

    public static uint TestVersionDllPassthrough(string versionDllPath, string targetFile) {
        IntPtr hMod = LoadLibraryExW(versionDllPath, IntPtr.Zero, 0x00000008u); // LOAD_WITH_ALTERED_SEARCH_PATH
        if (hMod == IntPtr.Zero) {
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error(), "LoadLibraryExW failed on " + versionDllPath);
        }
        try {
            IntPtr fnPtr = GetProcAddress(hMod, "GetFileVersionInfoSizeW");
            if (fnPtr == IntPtr.Zero) {
                throw new InvalidOperationException("GetProcAddress(GetFileVersionInfoSizeW) returned NULL");
            }
            var fn = Marshal.GetDelegateForFunctionPointer<GetFileVersionInfoSizeWDelegate>(fnPtr);
            uint handle = 0;
            return fn(targetFile, out handle);
        } finally {
            FreeLibrary(hMod);
        }
    }

    private static uint RvaToOffset(byte[] data, int secOff, int numSec, uint rva) {
        for (int i = 0; i < numSec; i++) {
            int off = secOff + i * 40;
            uint vsize = BitConverter.ToUInt32(data, off + 8);
            uint vaddr = BitConverter.ToUInt32(data, off + 12);
            uint rawSize = BitConverter.ToUInt32(data, off + 16);
            uint rawPtr = BitConverter.ToUInt32(data, off + 20);
            uint span = Math.Max(vsize, rawSize);
            if (rva >= vaddr && rva < vaddr + span) {
                uint delta = rva - vaddr;
                if (delta < rawSize) return rawPtr + delta;
            }
        }
        return 0;
    }

    private static string ReadAscii(byte[] data, uint offset) {
        if (offset == 0 || offset >= data.Length) return "";
        int end = (int)offset;
        while (end < data.Length && data[end] != 0) end++;
        return Encoding.ASCII.GetString(data, (int)offset, end - (int)offset);
    }

    public static string[] GetImportDlls(string path) {
        byte[] data = File.ReadAllBytes(path);
        int peOff = BitConverter.ToInt32(data, 0x3C);
        ushort numSec = BitConverter.ToUInt16(data, peOff + 6);
        ushort optSize = BitConverter.ToUInt16(data, peOff + 20);
        int optOff = peOff + 24;
        bool is64 = BitConverter.ToUInt16(data, optOff) == 0x20B;
        int ddOff = optOff + (is64 ? 112 : 96);
        uint impRva = BitConverter.ToUInt32(data, ddOff + 8);
        int secOff = optOff + optSize;
        var dlls = new List<string>();
        if (impRva == 0) return dlls.ToArray();
        uint descOff = RvaToOffset(data, secOff, numSec, impRva);
        while (descOff + 20 <= data.Length) {
            uint oft = BitConverter.ToUInt32(data, (int)descOff);
            uint nameRva = BitConverter.ToUInt32(data, (int)descOff + 12);
            uint ft = BitConverter.ToUInt32(data, (int)descOff + 16);
            if (oft == 0 && nameRva == 0 && ft == 0) break;
            dlls.Add(ReadAscii(data, RvaToOffset(data, secOff, numSec, nameRva)));
            descOff += 20;
        }
        return dlls.ToArray();
    }

    public static int GetExportCount(string path) {
        byte[] data = File.ReadAllBytes(path);
        int peOff = BitConverter.ToInt32(data, 0x3C);
        ushort numSec = BitConverter.ToUInt16(data, peOff + 6);
        ushort optSize = BitConverter.ToUInt16(data, peOff + 20);
        int optOff = peOff + 24;
        bool is64 = BitConverter.ToUInt16(data, optOff) == 0x20B;
        int ddOff = optOff + (is64 ? 112 : 96);
        uint expRva = BitConverter.ToUInt32(data, ddOff);
        if (expRva == 0) return 0;
        uint expOff = RvaToOffset(data, optOff + optSize, numSec, expRva);
        return BitConverter.ToInt32(data, (int)expOff + 24);
    }
}
'@

if (-not ("PortableSmokePe" -as [type])) {
    Add-Type -TypeDefinition $PeInspectSource -Language CSharp
}

Write-Host "[Smoke 1/6] Auditing ZIP hygiene: $ZipFullPath" -ForegroundColor Cyan
$zip = [System.IO.Compression.ZipFile]::OpenRead($ZipFullPath)
$topRoots = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$forbiddenPatterns = @(
    '(^|/)drivers/',
    '(^|/)\$PLUGINSDIR/',
    '(^|/)Uninstall\.exe$',
    '(^|/)PsExec64\.exe$',
    '(^|/)MicrosoftEdgeWebview2Setup\.exe$',
    '(^|/)cleanup_utils\.exe$',
    '(^|/)Upgrade\.exe$',
    '(^|/)GameViewerHealthd\.exe$',
    '(^|/)GameViewerLauncher\.exe$',
    '(^|/)dbghelp\.dll$',
    '(^|/)devobj\.dll$',
    '(^|/)profapi\.dll$',
    '(^|/)umpdc\.dll$',
    '(^|/)userenv\.dll$',
    '(^|/)user_info\.ini$',
    '(^|/)config\.ini$',
    '(^|/)remote_assist_code\.ini$',
    '\.slog$',
    'EBWebView/'
)
try {
    $fileCount = 0
    foreach ($entry in $zip.Entries) {
        $norm = $entry.FullName -replace '\\', '/'
        $first = ($norm -split '/')[0]
        if ($first) { [void]$topRoots.Add($first) }
        if ($norm.EndsWith('/')) { continue }
        $fileCount++
        foreach ($pat in $forbiddenPatterns) {
            if ($norm -match $pat) {
                throw "Forbidden ZIP entry found ($pat): $($entry.FullName)"
            }
        }
    }
    if ($topRoots.Count -ne 1) {
        throw "Expected exactly 1 root directory inside ZIP, got $($topRoots.Count): $($topRoots -join ', ')"
    }
    Write-Host "      OK: $fileCount files, single root '$($topRoots | Select-Object -First 1)', 0 forbidden entries"
} finally {
    $zip.Dispose()
}

$SmokeBase = Join-Path ([System.IO.Path]::GetTempPath()) ("gv-smoke-" + [Guid]::NewGuid().ToString("N"))
$ExtractTarget = Join-Path $SmokeBase "测试 便携版"

try {
    Write-Host "[Smoke 2/6] Extracting ZIP to Unicode+Space path: $ExtractTarget" -ForegroundColor Cyan
    New-Item -ItemType Directory -Force -Path $ExtractTarget | Out-Null
    [System.IO.Compression.ZipFile]::ExtractToDirectory($ZipFullPath, $ExtractTarget)

    $PortableRoot = (Get-ChildItem -Path $ExtractTarget -Directory | Select-Object -First 1).FullName
    $PortableExe  = Join-Path $PortableRoot "GameViewerPortable.exe"
    $ServiceExe   = Join-Path $PortableRoot "GameViewerService.exe"
    $ClientExe    = Join-Path $PortableRoot "bin\GameViewer.exe"
    $ServerExe    = Join-Path $PortableRoot "bin\GameViewerServer.exe"
    $ShimDll      = Join-Path $PortableRoot "bin\version.dll"
    $IniFile      = Join-Path $PortableRoot "portable.ini"
    $ReadmeFile   = Join-Path $PortableRoot "README_PORTABLE.txt"

    foreach ($req in @($PortableExe, $ServiceExe, $ClientExe, $ServerExe, $ShimDll, $IniFile, $ReadmeFile)) {
        if (-not (Test-Path $req)) { throw "Missing extracted file: $req" }
    }

    Write-Host "[Smoke 3/6] Checking UTF-8 no-BOM, manifests, Authenticode, and version.dll..." -ForegroundColor Cyan
    foreach ($tf in @($IniFile, $ReadmeFile)) {
        $raw = [System.IO.File]::ReadAllBytes($tf)
        if ($raw.Length -ge 3 -and $raw[0] -eq 0xEF -and $raw[1] -eq 0xBB -and $raw[2] -eq 0xBF) {
            throw "Unexpected UTF-8 BOM in $tf"
        }
        if ($raw -contains 0x08) {
            throw "Corrupted backspace byte (0x08) found in $tf"
        }
    }

    foreach ($ownExe in @($PortableExe, $ServiceExe)) {
        $text = [System.Text.Encoding]::UTF8.GetString([System.IO.File]::ReadAllBytes($ownExe))
        if ($text -notmatch 'level="asInvoker"') {
            throw "Missing asInvoker manifest in $ownExe"
        }
    }

    foreach ($signed in @($ClientExe, $ServerExe)) {
        $sig = Get-AuthenticodeSignature -FilePath $signed
        if ($sig.Status -ne "Valid" -or $sig.SignerCertificate.Subject -notmatch "NetEase") {
            throw "Authenticode invalid on $signed (Status=$($sig.Status))"
        }
    }

    $shimImports = [PortableSmokePe]::GetImportDlls($ShimDll)
    if ($shimImports.Count -ne 1 -or $shimImports[0] -ine "KERNEL32.dll") {
        throw "bin\version.dll expected only KERNEL32.dll import, got: $($shimImports -join ', ')"
    }
    $expCount = [PortableSmokePe]::GetExportCount($ShimDll)
    if ($expCount -ne 17) {
        throw "bin\version.dll expected 17 exports, got $expCount"
    }

    $savedEnv = $env:GV_PORTABLE_ROOT
    $env:GV_PORTABLE_ROOT = $null
    try {
        $verSize = [PortableSmokePe]::TestVersionDllPassthrough($ShimDll, $ClientExe)
        if ($verSize -le 0) {
            throw "version.dll passthrough GetFileVersionInfoSizeW returned $verSize"
        }
        Write-Host "      OK: version.dll imports=KERNEL32.dll, exports=17, passthrough verSize=$verSize"
    } finally {
        $env:GV_PORTABLE_ROOT = $savedEnv
    }

    # Snapshot host state
    $HostServiceBefore = Get-CimInstance Win32_Service -Filter "Name='GameViewerService'" -ErrorAction SilentlyContinue | Select-Object -First 1
    $HostProgramDataDir = Join-Path $env:ProgramData "Netease\GameViewer"
    $HostPdSnapshot = @{}
    if (Test-Path $HostProgramDataDir) {
        foreach ($item in (Get-ChildItem -Path $HostProgramDataDir -Recurse -File -ErrorAction SilentlyContinue)) {
            $HostPdSnapshot[$item.FullName] = "$($item.Length):$($item.LastWriteTimeUtc.Ticks)"
        }
    }

    Write-Host "[Smoke 4/6] Launching GameViewerPortable.exe (non-admin)..." -ForegroundColor Cyan
    $null = Start-Process -FilePath $PortableExe -WorkingDirectory $PortableRoot -PassThru

    $ipcReady = $false
    $serviceRunning = $false
    $serverRunning = $false
    $clientSeen = $false
    $portableConfigCreated = $false
    $normRoot = [System.IO.Path]::GetFullPath($PortableRoot).TrimEnd('\')

    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 350
        $procs = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
            $_.ExecutablePath -and $_.ExecutablePath.StartsWith($normRoot, [StringComparison]::OrdinalIgnoreCase)
        })
        if ($procs | Where-Object { $_.Name -ieq "GameViewerService.exe" }) { $serviceRunning = $true }
        if ($procs | Where-Object { $_.Name -ieq "GameViewerServer.exe" })  { $serverRunning  = $true }
        if ($procs | Where-Object { $_.Name -ieq "GameViewer.exe" })        { $clientSeen     = $true }

        if ([PortableSmokePe]::MutexExists("Global\GAMEVIEWER-IPC-SERVER-INIT-KEY-E59D03D6-1522-430B-8EEA-35904D724BC7") -or
            [PortableSmokePe]::MutexExists("Global\GAMEVIEWER-IPC-SERVER-INIT-KEY-E59D03D6-1522-430B-8EEA-35904D724BC7_PORTABLE")) {
            $ipcReady = $true
        }
        $portableCfg = Join-Path $PortableRoot "Data\ProgramData\Netease\GameViewer\config.ini"
        if (Test-Path $portableCfg) {
            $portableConfigCreated = $true
        }
        if ($serviceRunning -and $serverRunning -and $ipcReady -and $portableConfigCreated -and ($clientSeen -or $SkipGuiProcessCheck)) {
            break
        }
    }

    # Dump supervisor log for diagnostics
    $supLog = Join-Path $PortableRoot "log\portable-supervisor.log"
    if (Test-Path $supLog) {
        Write-Host "--- portable-supervisor.log ---"
        Get-Content $supLog | ForEach-Object { Write-Host "  $_" }
    }

    if (-not $serviceRunning) { throw "Portable GameViewerService.exe never started." }
    if (-not $serverRunning)  { throw "Portable GameViewerServer.exe never started." }
    if (-not $ipcReady)       { throw "Portable GameViewerServer.exe IPC readiness mutex never appeared." }
    if (-not $portableConfigCreated) { throw "Redirected Data\ProgramData\Netease\GameViewer\config.ini was not created." }
    if (-not $SkipGuiProcessCheck -and -not $clientSeen) {
        throw "Portable bin\GameViewer.exe was not observed running."
    }

    Write-Host "[Smoke 5/6] Verifying clean Job Object teardown..." -ForegroundColor Cyan
    $portableProcs = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
        $_.ExecutablePath -and $_.ExecutablePath.StartsWith($normRoot, [StringComparison]::OrdinalIgnoreCase)
    })
    $uiProc = $portableProcs | Where-Object { $_.Name -ieq "GameViewer.exe" } | Select-Object -First 1
    if ($uiProc) {
        Stop-Process -Id $uiProc.ProcessId -Force -ErrorAction SilentlyContinue
    } else {
        $svcProc = $portableProcs | Where-Object { $_.Name -ieq "GameViewerService.exe" } | Select-Object -First 1
        if ($svcProc) {
            Stop-Process -Id $svcProc.ProcessId -Force -ErrorAction SilentlyContinue
        }
    }

    $exitDeadline = (Get-Date).AddSeconds(8)
    $remaining = @()
    while ((Get-Date) -lt $exitDeadline) {
        Start-Sleep -Milliseconds 300
        $remaining = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
            $_.ExecutablePath -and $_.ExecutablePath.StartsWith($normRoot, [StringComparison]::OrdinalIgnoreCase)
        })
        if ($remaining.Count -eq 0) { break }
    }
    if ($remaining.Count -gt 0) {
        foreach ($r in $remaining) { Stop-Process -Id $r.ProcessId -Force -ErrorAction SilentlyContinue }
        throw "Residual portable processes remained after exit: $($remaining.Name -join ', ')"
    }

    Write-Host "[Smoke 6/6] Confirming host ProgramData and installed service untouched..." -ForegroundColor Cyan
    $HostServiceAfter = Get-CimInstance Win32_Service -Filter "Name='GameViewerService'" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($HostServiceBefore -and $HostServiceAfter -and ($HostServiceBefore.ProcessId -ne $HostServiceAfter.ProcessId)) {
        throw "Host GameViewerService PID changed ($($HostServiceBefore.ProcessId) -> $($HostServiceAfter.ProcessId))!"
    }
    if (Test-Path $HostProgramDataDir) {
        foreach ($item in (Get-ChildItem -Path $HostProgramDataDir -Recurse -File -ErrorAction SilentlyContinue)) {
            $sig = "$($item.Length):$($item.LastWriteTimeUtc.Ticks)"
            if (-not $HostPdSnapshot.ContainsKey($item.FullName) -or $HostPdSnapshot[$item.FullName] -ne $sig) {
                throw "Host ProgramData file modified/created during portable run: $($item.FullName)"
            }
        }
    }

    Write-Host "SMOKE TEST PASSED (0 residual processes, 0 host changes)." -ForegroundColor Green
} finally {
    # Ensure zero stray processes before cleanup
    if ($ExtractTarget -and (Test-Path $ExtractTarget)) {
        $normCleanup = [System.IO.Path]::GetFullPath($ExtractTarget).TrimEnd('\')
        $strays = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
            $_.ExecutablePath -and $_.ExecutablePath.StartsWith($normCleanup, [StringComparison]::OrdinalIgnoreCase)
        })
        foreach ($s in $strays) {
            Stop-Process -Id $s.ProcessId -Force -ErrorAction SilentlyContinue
        }
        Start-Sleep -Milliseconds 300
    }
    if (Test-Path $SmokeBase) {
        Remove-Item -Recurse -Force -Path $SmokeBase -ErrorAction SilentlyContinue
    }
}
