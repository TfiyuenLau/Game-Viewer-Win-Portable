<#
.SYNOPSIS
    Strict upstream compatibility gate for GameViewer portable packaging.

.DESCRIPTION
    Verifies all structural, GUID, IPC, Authenticode, manifest, and static PE import invariants
    required by GameViewerPortable.exe, GameViewerService.exe, and bin\version.dll.
    Accepts either an unpacked -PayloadDir or an -InstallerPath (unpacked to temp via 7z).
#>
[CmdletBinding()]
param(
    [string]$PayloadDir = "",
    [string]$InstallerPath = "",
    [string]$ReportPath = "",
    [string]$JsonReportPath = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($PayloadDir) -and [string]::IsNullOrWhiteSpace($InstallerPath)) {
    throw "Specify either -PayloadDir or -InstallerPath."
}

function Find-SevenZip {
    $cmd = Get-Command "7z.exe" -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $candidates = @()
    if ($env:SCOOP) {
        $candidates += (Join-Path $env:SCOOP "shims\7z.exe")
    }
    $candidates += @(
        "C:\Program Files\7-Zip\7z.exe",
        "C:\Program Files (x86)\7-Zip\7z.exe"
    )
    foreach ($p in $candidates) {
        if ($p -and (Test-Path $p)) { return $p }
    }
    throw "7z.exe not found in PATH or standard installation paths."
}

$PeHelperSource = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

public static class PeImportInspector {
    private static uint RvaToOffset(byte[] data, int sectionTableOffset, int numSections, uint rva) {
        for (int i = 0; i < numSections; i++) {
            int off = sectionTableOffset + i * 40;
            uint vsize = BitConverter.ToUInt32(data, off + 8);
            uint vaddr = BitConverter.ToUInt32(data, off + 12);
            uint rawSize = BitConverter.ToUInt32(data, off + 16);
            uint rawPtr = BitConverter.ToUInt32(data, off + 20);
            uint span = Math.Max(vsize, rawSize);
            if (rva >= vaddr && rva < vaddr + span) {
                uint delta = rva - vaddr;
                if (delta < rawSize) {
                    return rawPtr + delta;
                }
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

    public static Dictionary<string, HashSet<string>> GetStaticImports(string path) {
        var result = new Dictionary<string, HashSet<string>>(StringComparer.OrdinalIgnoreCase);
        byte[] data = File.ReadAllBytes(path);
        if (data.Length < 0x100 || data[0] != 'M' || data[1] != 'Z') {
            throw new InvalidDataException("Not a valid PE file: " + path);
        }
        int peOff = BitConverter.ToInt32(data, 0x3C);
        if (peOff <= 0 || peOff + 24 >= data.Length ||
            data[peOff] != 'P' || data[peOff + 1] != 'E' || data[peOff + 2] != 0 || data[peOff + 3] != 0) {
            throw new InvalidDataException("Invalid PE signature: " + path);
        }

        ushort numSections = BitConverter.ToUInt16(data, peOff + 6);
        ushort optSize = BitConverter.ToUInt16(data, peOff + 20);
        int optOff = peOff + 24;
        ushort magic = BitConverter.ToUInt16(data, optOff);
        bool isPe64 = (magic == 0x20B);
        int dataDirOffset = optOff + (isPe64 ? 112 : 96);
        int numDirs = BitConverter.ToInt32(data, optOff + (isPe64 ? 108 : 92));
        if (numDirs < 2) return result;

        uint importRva = BitConverter.ToUInt32(data, dataDirOffset + 8);
        if (importRva == 0) return result;

        int secOff = optOff + optSize;
        uint descOff = RvaToOffset(data, secOff, numSections, importRva);
        if (descOff == 0) return result;

        while (descOff + 20 <= data.Length) {
            uint oft = BitConverter.ToUInt32(data, (int)descOff);
            uint nameRva = BitConverter.ToUInt32(data, (int)descOff + 12);
            uint ft = BitConverter.ToUInt32(data, (int)descOff + 16);
            if (oft == 0 && nameRva == 0 && ft == 0) break;

            uint nameOff = RvaToOffset(data, secOff, numSections, nameRva);
            string dllName = ReadAscii(data, nameOff);
            if (!result.ContainsKey(dllName)) {
                result[dllName] = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            }

            uint thunkRva = (oft != 0) ? oft : ft;
            uint thunkOff = RvaToOffset(data, secOff, numSections, thunkRva);
            if (thunkOff != 0) {
                int step = isPe64 ? 8 : 4;
                while (thunkOff + step <= data.Length) {
                    ulong entry = isPe64
                        ? BitConverter.ToUInt64(data, (int)thunkOff)
                        : BitConverter.ToUInt32(data, (int)thunkOff);
                    if (entry == 0) break;
                    bool isOrdinal = isPe64 ? ((entry & 0x8000000000000000UL) != 0) : ((entry & 0x80000000UL) != 0);
                    if (!isOrdinal) {
                        uint ibnRva = (uint)(entry & 0x7FFFFFFFUL);
                        uint ibnOff = RvaToOffset(data, secOff, numSections, ibnRva);
                        if (ibnOff != 0 && ibnOff + 2 < data.Length) {
                            string fn = ReadAscii(data, ibnOff + 2);
                            if (!string.IsNullOrEmpty(fn)) {
                                result[dllName].Add(fn);
                            }
                        }
                    }
                    thunkOff += (uint)step;
                }
            }
            descOff += 20;
        }
        return result;
    }

    public static bool ContainsAsciiOrUtf16(byte[] data, string needle) {
        byte[] ascii = Encoding.ASCII.GetBytes(needle);
        byte[] utf16 = Encoding.Unicode.GetBytes(needle);
        return IndexOfBytes(data, ascii) >= 0 || IndexOfBytes(data, utf16) >= 0;
    }

    private static int IndexOfBytes(byte[] haystack, byte[] needle) {
        if (needle.Length == 0 || haystack.Length < needle.Length) return -1;
        byte first = needle[0];
        int limit = haystack.Length - needle.Length;
        for (int i = 0; i <= limit; i++) {
            if (haystack[i] != first) continue;
            bool match = true;
            for (int j = 1; j < needle.Length; j++) {
                if (haystack[i + j] != needle[j]) { match = false; break; }
            }
            if (match) return i;
        }
        return -1;
    }
}
'@

if (-not ("PeImportInspector" -as [type])) {
    Add-Type -TypeDefinition $PeHelperSource -Language CSharp
}

$TempDir = ""
$ResolvedPayload = $PayloadDir

try {
    if ([string]::IsNullOrWhiteSpace($ResolvedPayload)) {
        $sevenZip = Find-SevenZip
        $TempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("gv-compat-" + [Guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Force -Path $TempDir | Out-Null
        & $sevenZip x -y "-o$TempDir" $InstallerPath | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "7-Zip extraction failed ($LASTEXITCODE) for $InstallerPath"
        }
        $serverHit = Get-ChildItem -Path $TempDir -Recurse -File -Filter "GameViewerServer.exe" | Select-Object -First 1
        if (-not $serverHit) {
            throw "Could not locate GameViewerServer.exe inside unpacked installer."
        }
        $ResolvedPayload = $serverHit.DirectoryName
    } else {
        $ResolvedPayload = (Resolve-Path $ResolvedPayload).Path
    }

    $ClientExe   = Join-Path $ResolvedPayload "GameViewer.exe"
    $ServerExe   = Join-Path $ResolvedPayload "GameViewerServer.exe"
    $LauncherExe = Join-Path $ResolvedPayload "GameViewerLauncher.exe"
    $VersionDll  = Join-Path $ResolvedPayload "version.dll"

    if (-not (Test-Path $ClientExe))   { throw "Missing $ClientExe" }
    if (-not (Test-Path $ServerExe))   { throw "Missing $ServerExe" }

    $fvi = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($ClientExe)
    $Version = ($fvi.FileVersion -replace '[,\s]+', '.').Trim('.')
    if (-not $Version -or $Version -eq "0.0.0.0") {
        $Version = ($fvi.ProductVersion -replace '[,\s]+', '.').Trim('.')
    }

    $clientBytes = [System.IO.File]::ReadAllBytes($ClientExe)
    $serverBytes = [System.IO.File]::ReadAllBytes($ServerExe)
    $launcherBytes = if (Test-Path $LauncherExe) { [System.IO.File]::ReadAllBytes($LauncherExe) } else { $null }

    $clientImports = [PeImportInspector]::GetStaticImports($ClientExe)
    $serverImports = [PeImportInspector]::GetStaticImports($ServerExe)

    $checks = New-Object System.Collections.Generic.List[object]
    function Add-Check([string]$Id, [bool]$Passed, [string]$Detail) {
        $checks.Add([pscustomobject]@{
            id     = $Id
            passed = $Passed
            detail = $Detail
        })
    }

    # 1. Authenticode
    foreach ($pair in @(@{ name = "GameViewer.exe"; path = $ClientExe }, @{ name = "GameViewerServer.exe"; path = $ServerExe })) {
        $sig = Get-AuthenticodeSignature -FilePath $pair.path
        $ok = ($sig.Status -eq "Valid" -and $sig.SignerCertificate.Subject -match "NetEase")
        Add-Check "Authenticode ($($pair.name))" $ok "Status=$($sig.Status), Subject=$($sig.SignerCertificate.Subject)"
    }

    # 2. Launch token GUID
    $launchGuid = "4B6671A6-B8EA-4597-A9B7-3EFA8575855F"
    $guidInClient = [PeImportInspector]::ContainsAsciiOrUtf16($clientBytes, $launchGuid)
    $guidInLauncher = if ($launcherBytes) { [PeImportInspector]::ContainsAsciiOrUtf16($launcherBytes, $launchGuid) } else { $false }
    $guidDetail = "Client=$guidInClient, Launcher=$guidInLauncher"
    if ((-not $guidInClient -or -not $guidInLauncher) -and $launcherBytes) {
        $lText = [System.Text.Encoding]::ASCII.GetString($launcherBytes)
        $cands = @([regex]::Matches($lText, '[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}') | ForEach-Object { $_.Value } | Sort-Object -Unique | Select-Object -First 10)
        if ($cands.Count -gt 0) {
            $guidDetail += "; Launcher UUID candidates: $($cands -join ', ')"
        }
    }
    Add-Check "Launch Token GUID ($launchGuid)" ($guidInClient -and $guidInLauncher) $guidDetail

    # 3. Service name gate
    $svcStrDirect = [PeImportInspector]::ContainsAsciiOrUtf16($clientBytes, "GameViewerService.exe")
    $svcStrSplit  = ([PeImportInspector]::ContainsAsciiOrUtf16($clientBytes, "GameViewer") -and [PeImportInspector]::ContainsAsciiOrUtf16($clientBytes, "Service.exe"))
    Add-Check "Service Process Gate (GameViewerService.exe)" ($svcStrDirect -or $svcStrSplit) "Direct=$svcStrDirect, Split=$svcStrSplit"

    # 4. IPC / Event / Mutex invariants
    $ipcSpecs = @(
        @{ name = "ServiceMonitor Event"; str = "Global\Session-390E1176-E8F4-4474-A211-B8BC0511F864"; inClient = $false; inServer = $true },
        @{ name = "IPC Named Pipe";       str = "GAMEVIEWER-IPC-SERVER-8C83A13E-D2C4-450C-B69E-6427B73FBD7B"; inClient = $true; inServer = $true },
        @{ name = "IPC Readiness Mutex";  str = "GAMEVIEWER-IPC-SERVER-INIT-KEY-E59D03D6-1522-430B-8EEA-35904D724BC7"; inClient = $true; inServer = $true },
        @{ name = "Server Instance Mutex";str = "_GAME_VIEWER_SERVER_INSTANCE_MUTEX_"; inClient = $false; inServer = $true },
        @{ name = "Client LocalServer";   str = "uu-guest-122D7478-9128-43AF-AB6E-9350D31F436D"; inClient = $true; inServer = $false }
    )
    foreach ($spec in $ipcSpecs) {
        $cOk = if ($spec.inClient) { [PeImportInspector]::ContainsAsciiOrUtf16($clientBytes, $spec.str) } else { $true }
        $sOk = if ($spec.inServer) { [PeImportInspector]::ContainsAsciiOrUtf16($serverBytes, $spec.str) } else { $true }
        Add-Check "$($spec.name) ($($spec.str))" ($cOk -and $sOk) "Client=$cOk (req=$($spec.inClient)), Server=$sOk (req=$($spec.inServer))"
    }

    # 5. Static PE imports
    function Test-Import($ImportDict, [string]$Dll, [string]$Func) {
        if (-not $ImportDict.ContainsKey($Dll)) { return $false }
        if ([string]::IsNullOrEmpty($Func)) { return $true }
        return $ImportDict[$Dll].Contains($Func)
    }

    $cVer = Test-Import $clientImports "VERSION.dll" ""
    $sVer = Test-Import $serverImports "VERSION.dll" ""
    Add-Check "Static Import VERSION.dll" ($cVer -and $sVer) "Client=$cVer, Server=$sVer"

    $cKnown = Test-Import $clientImports "SHELL32.dll" "SHGetKnownFolderPath"
    $sKnown = Test-Import $serverImports "SHELL32.dll" "SHGetKnownFolderPath"
    Add-Check "Static Import SHELL32!SHGetKnownFolderPath" ($cKnown -and $sKnown) "Client=$cKnown, Server=$sKnown"

    $cOpenSvc = Test-Import $clientImports "ADVAPI32.dll" "OpenServiceW"
    Add-Check "Static Import ADVAPI32!OpenServiceW (Client)" $cOpenSvc "Client=$cOpenSvc"

    # 6. No shim collision
    $noVersionDll = -not (Test-Path $VersionDll)
    Add-Check "No Upstream version.dll Collision" $noVersionDll "Exists=$(Test-Path $VersionDll)"

    # 7. Manifest non-elevation
    $cReqAdmin = [PeImportInspector]::ContainsAsciiOrUtf16($clientBytes, "requireAdministrator")
    $sReqAdmin = [PeImportInspector]::ContainsAsciiOrUtf16($serverBytes, "requireAdministrator")
    Add-Check "Non-Elevation Manifests" ((-not $cReqAdmin) -and (-not $sReqAdmin)) "ClientRequireAdmin=$cReqAdmin, ServerRequireAdmin=$sReqAdmin"

    $failedCount = @($checks | Where-Object { -not $_.passed }).Count
    $allPassed = ($failedCount -eq 0)

    $mdLines = @(
        "# GameViewer Portable Compatibility Gate Report",
        "",
        "- **Detected Version**: ``$Version``",
        "- **Overall Result**: $(if ($allPassed) { 'PASS' } else { "FAIL ($failedCount failed)" })",
        "",
        "| Check | Status | Details |",
        "|---|---|---|"
    )
    foreach ($c in $checks) {
        $st = if ($c.passed) { "PASS" } else { "**FAIL**" }
        $det = ($c.detail -replace '\|', '\|')
        $mdLines += "| $($c.id) | $st | $det |"
    }
    $mdContent = ($mdLines -join "`n") + "`n"

    if (-not [string]::IsNullOrWhiteSpace($ReportPath)) {
        $rpParent = Split-Path -Parent $ReportPath
        if ($rpParent -and -not (Test-Path $rpParent)) {
            New-Item -ItemType Directory -Force -Path $rpParent | Out-Null
        }
        [System.IO.File]::WriteAllText($ReportPath, $mdContent, [System.Text.UTF8Encoding]::new($false))
    }

    if (-not [string]::IsNullOrWhiteSpace($JsonReportPath)) {
        $jpParent = Split-Path -Parent $JsonReportPath
        if ($jpParent -and -not (Test-Path $jpParent)) {
            New-Item -ItemType Directory -Force -Path $jpParent | Out-Null
        }
        $jsonObj = [pscustomobject]@{
            version      = $Version
            passed       = $allPassed
            failed_count = $failedCount
            checks       = $checks
        }
        [System.IO.File]::WriteAllText($JsonReportPath, ($jsonObj | ConvertTo-Json -Depth 5), [System.Text.UTF8Encoding]::new($false))
    }

    foreach ($c in $checks) {
        $color = if ($c.passed) { "Green" } else { "Red" }
        $tag = if ($c.passed) { "PASS" } else { "FAIL" }
        Write-Host ("  [{0}] {1} :: {2}" -f $tag, $c.id, $c.detail) -ForegroundColor $color
    }

    if (-not $allPassed) {
        throw "Compatibility gate failed ($failedCount check(s) failed)."
    }
} finally {
    if ($TempDir -and (Test-Path $TempDir)) {
        Remove-Item -Recurse -Force -Path $TempDir -ErrorAction SilentlyContinue
    }
}
