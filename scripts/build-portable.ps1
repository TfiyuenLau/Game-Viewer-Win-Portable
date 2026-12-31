<#
.SYNOPSIS
    Builds a clean, non-admin, unmodified-binary portable ZIP package of Netease UU Remote (GameViewer).

.DESCRIPTION
    Unpacks an official uuyc_*.exe NSIS installer using 7-Zip, compiles the lightweight user-mode
    portable launcher (GameViewerPortable.exe), supervisor (GameViewerService.exe), and in-process
    version.dll forwarder/IAT shim using llvm-mingw, verifies Authenticode signatures of official
    binaries, excludes admin/driver/updater/System32 files, and outputs dist\GameViewer-Portable-<ver>.zip.

.PARAMETER InstallerPath
    Path to the official Netease uuyc_*.exe installer. If omitted, auto-detects uuyc_*.exe / uuyc-*.exe
    in the repository root.

.PARAMETER OutputDir
    Output directory for the portable ZIP (default: <repo>\dist).

.PARAMETER KeepStaging
    Keep the temporary staging directory after packaging (useful for inspection or smoke testing).

.PARAMETER SkipCompatCheck
    Skip running scripts\check-compatibility.ps1 against the unpacked payload before compiling.

.PARAMETER ExpectedVersion
    If specified, require the extracted GameViewer.exe version to match the selected installer version.

.PARAMETER WriteChecksum
    Write SHA256SUMS.txt alongside the output ZIP in -OutputDir.
#>
[CmdletBinding()]
param(
    [string]$InstallerPath,
    [string]$OutputDir,
    [switch]$KeepStaging,
    [switch]$SkipCompatCheck,
    [switch]$WriteChecksum,
    [string]$ExpectedVersion = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$SrcDir   = Join-Path $RepoRoot "src\portable"

if (-not $OutputDir) {
    $OutputDir = Join-Path $RepoRoot "dist"
} elseif (-not [System.IO.Path]::IsPathRooted($OutputDir)) {
    $OutputDir = Join-Path $RepoRoot $OutputDir
}

# --- Locate installer ---
if (-not $InstallerPath) {
    $candidates = @(@(
        Get-ChildItem -Path $RepoRoot -File -Filter "uuyc_*.exe" -ErrorAction SilentlyContinue
        Get-ChildItem -Path $RepoRoot -File -Filter "uuyc-*.exe" -ErrorAction SilentlyContinue
    ) | Sort-Object LastWriteTime -Descending)
    if ($candidates.Count -eq 0) {
        throw "No uuyc_*.exe or uuyc-*.exe installer found in $RepoRoot. Specify -InstallerPath."
    }
    $InstallerPath = $candidates[0].FullName
} else {
    $InstallerPath = (Resolve-Path $InstallerPath).Path
}
Write-Host "[1/7] Installer: $InstallerPath" -ForegroundColor Cyan

# --- Locate tools (7z, gcc, windres) ---
function Find-Tool([string]$Name, [string[]]$FallbackPaths) {
    $cmd = Get-Command $Name -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    foreach ($p in $FallbackPaths) {
        if ($p -and (Test-Path $p)) { return $p }
    }
    throw "Required tool '$Name' not found in PATH or fallback locations: $($FallbackPaths -join ', ')."
}

$scoopRoot = if ($env:SCOOP) { $env:SCOOP } else { "" }
$SevenZip = Find-Tool "7z.exe" @(
    $(if ($scoopRoot) { Join-Path $scoopRoot "shims\7z.exe" } else { $null }),
    "C:\Program Files\7-Zip\7z.exe",
    "C:\Program Files (x86)\7-Zip\7z.exe"
)
$Gcc = Find-Tool "gcc.exe" @(
    $(if ($scoopRoot) { Join-Path $scoopRoot "apps\llvm-mingw\current\bin\gcc.exe" } else { $null }),
    "C:\ProgramData\mingw64\mingw64\bin\gcc.exe"
)
$Windres = Find-Tool "windres.exe" @(
    $(if ($scoopRoot) { Join-Path $scoopRoot "apps\llvm-mingw\current\bin\windres.exe" } else { $null }),
    "C:\ProgramData\mingw64\mingw64\bin\windres.exe"
)
Write-Host "      7z:      $SevenZip"
Write-Host "      gcc:     $Gcc"
Write-Host "      windres: $Windres"

# --- Create clean staging directory ---
$StagingRoot = Join-Path $RepoRoot ("work\staging-" + (Get-Date -Format "yyyyMMdd-HHmmss"))
$UnpackDir   = Join-Path $StagingRoot "unpacked"
$ObjDir      = Join-Path $StagingRoot "obj"
New-Item -ItemType Directory -Force -Path $UnpackDir, $ObjDir | Out-Null

try {
    # --- Unpack NSIS installer ---
    Write-Host "[2/7] Unpacking installer with 7-Zip..." -ForegroundColor Cyan
    & $SevenZip x -y "-o$UnpackDir" $InstallerPath | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "7-Zip extraction failed with exit code $LASTEXITCODE"
    }

    # Dynamically locate payload directory containing GameViewerServer.exe + GameViewer.exe
    $serverHit = Get-ChildItem -Path $UnpackDir -Recurse -File -Filter "GameViewerServer.exe" | Select-Object -First 1
    if (-not $serverHit) {
        throw "Could not locate GameViewerServer.exe inside unpacked installer ($UnpackDir)."
    }
    $PayloadDir = $serverHit.DirectoryName
    $MainExePath = Join-Path $PayloadDir "GameViewer.exe"
    if (-not (Test-Path $MainExePath)) {
        throw "Could not locate GameViewer.exe alongside GameViewerServer.exe in $PayloadDir."
    }

    # --- Extract version dynamically ---
    $fvi = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($MainExePath)
    $Version = ($fvi.FileVersion -replace '[,\s]+', '.').Trim('.')
    if (-not $Version -or $Version -eq "0.0.0.0") {
        $Version = ($fvi.ProductVersion -replace '[,\s]+', '.').Trim('.')
    }
    if (-not $Version) {
        $Version = "unknown"
    }
    if ($ExpectedVersion -and $Version -ne $ExpectedVersion) {
        throw "Payload version mismatch: selected '$ExpectedVersion', extracted '$Version'."
    }
    Write-Host "[3/7] Detected GameViewer version: $Version (payload: $PayloadDir)" -ForegroundColor Cyan

    if (-not $SkipCompatCheck) {
        $compatScript = Join-Path $PSScriptRoot "check-compatibility.ps1"
        if (Test-Path $compatScript) {
            Write-Host "      Running compatibility gate..." -ForegroundColor Cyan
            & $compatScript -PayloadDir $PayloadDir
            if ($LASTEXITCODE -ne 0) {
                throw "Compatibility check failed for payload at $PayloadDir"
            }
        }
    }

    $FolderName   = "GameViewer-Portable-$Version"
    $PortableRoot = Join-Path $StagingRoot $FolderName
    $PortableBin  = Join-Path $PortableRoot "bin"
    New-Item -ItemType Directory -Force -Path $PortableRoot, $PortableBin | Out-Null
    New-Item -ItemType Directory -Force -Path `
        (Join-Path $PortableRoot "Data\ProgramData"), `
        (Join-Path $PortableRoot "Data\LocalAppData"), `
        (Join-Path $PortableRoot "config\sensor"), `
        (Join-Path $PortableRoot "log") | Out-Null

    # --- Copy allowed payload files into bin\ ---
    Write-Host "[4/7] Assembling clean portable bin\ tree..." -ForegroundColor Cyan
    $ExcludedDirs = @(
        "drivers",
        "`$PLUGINSDIR"
    )
    $ExcludedFiles = @(
        "Uninstall.exe",
        "PsExec64.exe",
        "MicrosoftEdgeWebview2Setup.exe",
        "cleanup_utils.exe",
        "Upgrade.exe",
        "GameViewerHealthd.exe",
        "GameViewerLauncher.exe",
        "GameViewerService.exe",
        # Never bundle host System32 DLLs
        "dbghelp.dll",
        "devobj.dll",
        "profapi.dll",
        "umpdc.dll",
        "userenv.dll"
    )
    $ExcludedDirSet  = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $ExcludedFileSet = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($d in $ExcludedDirs)  { [void]$ExcludedDirSet.Add($d) }
    foreach ($f in $ExcludedFiles) { [void]$ExcludedFileSet.Add($f) }

    foreach ($entry in Get-ChildItem -Path $PayloadDir) {
        if ($entry.PSIsContainer) {
            if ($ExcludedDirSet.Contains($entry.Name)) { continue }
            Copy-Item -Path $entry.FullName -Destination (Join-Path $PortableBin $entry.Name) -Recurse -Force
        } else {
            if ($ExcludedFileSet.Contains($entry.Name)) { continue }
            Copy-Item -Path $entry.FullName -Destination (Join-Path $PortableBin $entry.Name) -Force
        }
    }

    # --- Compile portable C components ---
    Write-Host "[5/7] Compiling portable C components with llvm-mingw..." -ForegroundColor Cyan
    $AppRes = Join-Path $ObjDir "app.res"

    & $Windres (Join-Path $SrcDir "app.rc") -O coff -o $AppRes
    if ($LASTEXITCODE -ne 0) { throw "windres failed ($LASTEXITCODE)" }

    & $Gcc -O2 -s -Wall -Wextra -mwindows -municode `
        (Join-Path $SrcDir "GameViewerPortable.c") $AppRes `
        -lshell32 -o (Join-Path $PortableRoot "GameViewerPortable.exe")
    if ($LASTEXITCODE -ne 0) { throw "Compilation of GameViewerPortable.exe failed ($LASTEXITCODE)" }

    & $Gcc -O2 -s -Wall -Wextra -mwindows -municode `
        (Join-Path $SrcDir "GameViewerService.c") $AppRes `
        -lshell32 -o (Join-Path $PortableRoot "GameViewerService.exe")
    if ($LASTEXITCODE -ne 0) { throw "Compilation of GameViewerService.exe failed ($LASTEXITCODE)" }

    & $Gcc -O2 -s -Wall -Wextra -fno-builtin -shared -nostdlib -e DllMain `
        (Join-Path $SrcDir "version_shim.c") (Join-Path $SrcDir "version_shim.def") `
        -lkernel32 -o (Join-Path $PortableBin "version.dll")
    if ($LASTEXITCODE -ne 0) { throw "Compilation of bin\version.dll failed ($LASTEXITCODE)" }

    # --- Write portable.ini and README_PORTABLE.txt (UTF-8 without BOM) ---
    $Utf8NoBom = [System.Text.UTF8Encoding]::new($false)

    $PortableIni = @'
; Netease UU Remote (GameViewer) Portable Configuration
; All values shown below are the defaults.

[Portable]
; Redirect FOLDERID_ProgramData and FOLDERID_LocalAppData into .\Data\
; 1 = enabled (default, keeps host C:\ProgramData and %LOCALAPPDATA% clean)
; 0 = disabled (equivalent to --no-shim)
redirect_paths=1

; Isolate GameViewer IPC named pipes & mutexes from an already-installed copy
; auto = automatically isolate if an existing GameViewerServer instance is detected (default)
; 1    = always isolate (equivalent to --isolated)
; 0    = never isolate (use stock IPC names)
isolate_ipc=auto

; Keep bin\GameViewerServer.exe running after the UI window exits
; 0 = terminate cleanly via Win32 Job Object when UI exits (default)
; 1 = leave GameViewerServer.exe running
keep_server_on_exit=0
'@
    [System.IO.File]::WriteAllText((Join-Path $PortableRoot "portable.ini"), $PortableIni + "`r`n", $Utf8NoBom)

    $ReadmeTemplate = @'
Netease UU Remote (GameViewer v__VERSION__) - Portable Edition
==============================================================

Quick Start
-----------
1. Extract the entire folder to any writable location (USB drive, Desktop, etc.).
2. Double-click `GameViewerPortable.exe` (no Administrator privileges required).
3. All portable configuration, credentials, and WebView2 cache are stored in `.\Data\`,
   `.\config\`, and `.\log\`.

Command-Line Options
--------------------
  GameViewerPortable.exe [--isolated] [--no-shim] [--auto-run] [uuremote://...]

  --isolated   Force isolated IPC namespace (_PORTABLE suffix) so this portable copy can
               run side-by-side with an existing installed copy of Netease UU Remote.
               (By default `isolate_ipc=auto` in portable.ini enables this automatically
               if an external GameViewerServer instance is detected.)
  --no-shim    Disable ProgramData/LocalAppData path redirection (uses host paths).

Architecture Notes
------------------
- `bin\GameViewer.exe` and `bin\GameViewerServer.exe` are 100% unmodified official Netease
  binaries with intact Authenticode signatures.
- `GameViewerService.exe` in this folder is a lightweight user-mode supervisor (NOT a
  Windows Service) that manages `bin\GameViewerServer.exe` and `bin\GameViewer.exe` inside
  a Win32 Job Object so zero background processes remain after exit.
- `bin\version.dll` is a ~10 KB forwarder shim that redirects only GameViewer's
  `SHGetKnownFolderPath` calls (ProgramData/LocalAppData), blocks SCM access to any
  host-installed `GameViewerService`, and (when isolated) suffixes its 5 IPC/mutex/event
  names. It is a pure passthrough when `GV_PORTABLE_ROOT` is unset.

Capabilities & Non-Admin Limitations
------------------------------------
- Controller mode: Fully supported (login, device list, remote view/control, clipboard,
  file transfer, WebView2 UI).
- Host mode (degraded user-mode): Standard desktop streaming and mouse/keyboard input
  (via native SendInput fallback) work without admin. UAC secure desktop, lock screen,
  Ctrl+Alt+Del (SendSAS), virtual display (IddCx), virtual gamepad (ViGEmBus), and virtual
  audio (nevaudio) require kernel drivers/SYSTEM service and are unavailable in portable mode.
- Client UI preferences in `HKCU\Software\Netease\GameViewer` are written to the current
  user's registry hive (standard non-admin user scope).
'@
    $ReadmePortable = $ReadmeTemplate.Replace("__VERSION__", $Version)
    [System.IO.File]::WriteAllText((Join-Path $PortableRoot "README_PORTABLE.txt"), $ReadmePortable + "`r`n", $Utf8NoBom)

    # --- Pre-pack verification ---
    Write-Host "[6/7] Verifying official Authenticode signatures & tree hygiene..." -ForegroundColor Cyan
    foreach ($signedExe in @("bin\GameViewer.exe", "bin\GameViewerServer.exe")) {
        $full = Join-Path $PortableRoot $signedExe
        $sig = Get-AuthenticodeSignature -FilePath $full
        if ($sig.Status -ne "Valid" -or $sig.SignerCertificate.Subject -notmatch "NetEase") {
            throw "Authenticode signature check failed for $signedExe (Status=$($sig.Status), Subject=$($sig.SignerCertificate.Subject))"
        }
        Write-Host "      OK: $signedExe ($($sig.Status), $($sig.SignerCertificate.Subject -replace ',.*',''))"
    }

    foreach ($forbidden in ($ExcludedFiles + $ExcludedDirs)) {
        $checkPath = Join-Path $PortableBin $forbidden
        if (Test-Path $checkPath) {
            throw "Hygiene check failed: forbidden entry still present at $checkPath"
        }
    }

    # --- Package ZIP ---
    Write-Host "[7/7] Creating portable ZIP archive..." -ForegroundColor Cyan
    New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
    $ZipPath = Join-Path $OutputDir "$FolderName.zip"
    if (Test-Path $ZipPath) { Remove-Item -Force $ZipPath }

    Push-Location $StagingRoot
    try {
        & $SevenZip a -tzip -mx=7 $ZipPath $FolderName | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "7-Zip archive creation failed with exit code $LASTEXITCODE"
        }
    } finally {
        Pop-Location
    }

    $zipInfo = Get-Item $ZipPath
    $allFiles = @(Get-ChildItem -Path $PortableRoot -Recurse -File)
    $uncompressedBytes = ($allFiles | Measure-Object -Property Length -Sum).Sum
    $sha256 = (Get-FileHash -Path $ZipPath -Algorithm SHA256).Hash

    if ($WriteChecksum) {
        $sumPath = Join-Path $OutputDir "SHA256SUMS.txt"
        $sumLine = "$($sha256.ToLowerInvariant())  $($zipInfo.Name)`n"
        [System.IO.File]::WriteAllText($sumPath, $sumLine, [System.Text.UTF8Encoding]::new($false))
        Write-Host "  Checksum File:     $sumPath"
    }

    Write-Host ""
    Write-Host "Build succeeded!" -ForegroundColor Green
    Write-Host "  ZIP Path:          $ZipPath"
    Write-Host ("  ZIP Size:          {0:N2} MiB ({1:N0} bytes)" -f ($zipInfo.Length / 1MB), $zipInfo.Length)
    Write-Host ("  Uncompressed Size: {0:N2} MiB ({1} files)" -f ($uncompressedBytes / 1MB), $allFiles.Count)
    Write-Host "  ZIP SHA-256:       $sha256"
    if ($KeepStaging) {
        Write-Host "  Staging Kept:      $PortableRoot"
    }
} finally {
    if (-not $KeepStaging -and (Test-Path $StagingRoot)) {
        Remove-Item -Recurse -Force $StagingRoot -ErrorAction SilentlyContinue
    }
}
