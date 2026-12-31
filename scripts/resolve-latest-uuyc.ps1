<#
.SYNOPSIS
    Resolves (and optionally downloads + verifies) the latest official NetEase UU Remote Windows installer.

.DESCRIPTION
    Queries NetEase's official release redirect endpoint (`https://api.nrd.nie.163.com/api/v1/release/dl/1?channel=gwqd`)
    without following the redirect, extracts the CDN URL and version string, and optionally downloads and
    Authenticode-verifies the installer.

.PARAMETER FeedUrl
    Official NetEase redirect URL.

.PARAMETER OverrideUrl
    Optional explicit installer URL (bypasses FeedUrl redirect lookup).

.PARAMETER ResolvedUrl
    Previously resolved official CDN URL. Skip the initial feed lookup but allow same-version refreshes on partial downloads.
    Mutually exclusive with OverrideUrl.

.PARAMETER DownloadTo
    Optional destination file path to download the installer to.

.PARAMETER ExpectedVersion
    Reject a feed or override URL that no longer matches the version selected for this build.

.PARAMETER GitHubOutput
    If set and $env:GITHUB_OUTPUT is defined, writes outputs (version, tag, download_url, filename, installer_sha256).

.PARAMETER SkipSignatureCheck
    Skip Authenticode signature verification after downloading (not recommended).
#>
[CmdletBinding()]
param(
    [string]$FeedUrl = "https://api.nrd.nie.163.com/api/v1/release/dl/1?channel=gwqd",
    [string]$OverrideUrl = "",
    [string]$DownloadTo = "",
    [switch]$GitHubOutput,
    [switch]$SkipSignatureCheck,
    [string]$ExpectedVersion = "",
    [string]$ResolvedUrl = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Resolve-RedirectLocation([string]$Url) {
    $req = [System.Net.HttpWebRequest]::Create($Url)
    $req.Method = "GET"
    $req.AllowAutoRedirect = $false
    $req.Timeout = 30000
    $req.UserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64)"

    $status = 0
    $location = ""
    try {
        $resp = [System.Net.HttpWebResponse]$req.GetResponse()
        try {
            $status = [int]$resp.StatusCode
            $location = [string]$resp.Headers["Location"]
        } finally {
            $resp.Close()
        }
    } catch [System.Net.WebException] {
        $resp = [System.Net.HttpWebResponse]$_.Exception.Response
        if (-not $resp) { throw }
        try {
            $status = [int]$resp.StatusCode
            $location = [string]$resp.Headers["Location"]
        } finally {
            $resp.Close()
        }
    }

    if ($status -notin @(301, 302, 303, 307, 308) -or [string]::IsNullOrWhiteSpace($location)) {
        throw "Expected HTTP 30x redirect with Location header from '$Url', got status $status."
    }
    return $location
}

function Parse-VersionFromUrl([string]$Url) {
    if ($Url -match 'UURemote_Setup_(\d+\.\d+\.\d+\.\d+)_') {
        return $Matches[1]
    }
    if ($Url -match '[?&]n=uuyc[_-](\d+\.\d+\.\d+(?:\.\d+)?)') {
        return $Matches[1]
    }
    if ($Url -match 'uuyc[_-](\d+\.\d+\.\d+(?:\.\d+)?)') {
        return $Matches[1]
    }
    return ""
}

function Parse-FilenameFromUrl([string]$Url) {
    try {
        $uri = [System.Uri]$Url
        $leaf = [System.IO.Path]::GetFileName($uri.AbsolutePath)
        if (-not [string]::IsNullOrWhiteSpace($leaf)) {
            return $leaf
        }
    } catch { }
    if ($Url -match '[?&]n=([^&]+)') {
        return $Matches[1]
    }
    return "uuyc_installer.exe"
}

if ($OverrideUrl.Trim() -and $ResolvedUrl.Trim()) {
    throw "OverrideUrl and ResolvedUrl are mutually exclusive."
}
$fromFeed = [string]::IsNullOrWhiteSpace($OverrideUrl)
$downloadUrl = if ($fromFeed) { $ResolvedUrl.Trim() } else { $OverrideUrl.Trim() }
if ($fromFeed -and -not $downloadUrl) {
    $downloadUrl = Resolve-RedirectLocation -Url $FeedUrl
}

$version = Parse-VersionFromUrl -Url $downloadUrl
if ($fromFeed -and -not $version) { throw "Official feed URL contains no recognizable version." }
if ($ExpectedVersion -and $version -ne $ExpectedVersion) {
    throw "Installer version changed: expected '$ExpectedVersion', got '$version'. Re-run version detection."
}
$sha256 = ""

if (-not [string]::IsNullOrWhiteSpace($DownloadTo)) {
    $destFull = $DownloadTo
    if (-not [System.IO.Path]::IsPathRooted($destFull)) {
        $destFull = Join-Path (Get-Location).Path $destFull
    }
    $destParent = Split-Path -Parent $destFull
    if ($destParent -and -not (Test-Path -LiteralPath $destParent)) {
        New-Item -ItemType Directory -Force -Path $destParent | Out-Null
    }

    # Keep the old destination intact until a complete, verified file is ready.
    # Use an .exe extension so Authenticode can select the correct file handler.
    $tempPath = Join-Path $destParent ("uuyc-{0}.part.exe" -f [guid]::NewGuid())
    try {
        $curl = Get-Command "curl.exe" -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($curl) {
            # --retry handles transient HTTP errors but not CURLE_PARTIAL_FILE (18).
            $PSNativeCommandUseErrorActionPreference = $false  # Inspect curl exit codes ourselves.
            $maxAttempts = 3
            for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
                & $curl.Source -fsSL --retry 3 --retry-delay 2 --connect-timeout 20 --max-time 300 -o $tempPath -- $downloadUrl
                $code = $LASTEXITCODE
                if ($code -eq 0) { break }
                if ($code -ne 18 -or $attempt -eq $maxAttempts) {
                    throw "curl.exe download failed with exit code $code (attempt $attempt/$maxAttempts)"
                }

                [System.IO.File]::Delete($tempPath)
                Write-Warning "Incomplete installer (curl 18, attempt $attempt/$maxAttempts). Retrying from byte zero."
                Start-Sleep -Seconds (2 * $attempt)
                # Refresh expiring CDN URLs, but never switch versions or replace a manual URL.
                if ($fromFeed -and $version) {
                    $nextUrl = Resolve-RedirectLocation -Url $FeedUrl
                    $nextVersion = Parse-VersionFromUrl -Url $nextUrl
                    if ($nextVersion -eq $version) {
                        $downloadUrl = $nextUrl
                    } else {
                        Write-Warning "Feed now offers '$nextVersion'; keeping selected version '$version' and retrying the original URL."
                    }
                }
            }
        } else {
            $prevProg = $ProgressPreference
            $ProgressPreference = "SilentlyContinue"
            try {
                Invoke-WebRequest -Uri $downloadUrl -OutFile $tempPath -UseBasicParsing
            } finally {
                $ProgressPreference = $prevProg
            }
        }

        if (-not (Test-Path -LiteralPath $tempPath -PathType Leaf) -or (Get-Item -LiteralPath $tempPath).Length -eq 0) {
            throw "Downloaded installer missing or empty."
        }

        $sha256 = (Get-FileHash -LiteralPath $tempPath -Algorithm SHA256).Hash

        if (-not $SkipSignatureCheck) {
            $sig = Get-AuthenticodeSignature -LiteralPath $tempPath
            if ($sig.Status -ne "Valid" -or -not $sig.SignerCertificate -or $sig.SignerCertificate.Subject -notmatch "NetEase") {
                throw "Downloaded installer failed NetEase Authenticode check (Status=$($sig.Status))"
            }
        }

        if ([string]::IsNullOrWhiteSpace($version)) {
            $fvi = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($tempPath)
            $cand = ($fvi.ProductVersion -replace '[,\s]+', '.').Trim('.')
            if (-not $cand -or $cand -eq "0.0.0.0") {
                $cand = ($fvi.FileVersion -replace '[,\s]+', '.').Trim('.')
            }
            if ($cand -and $cand -ne "0.0.0.0") {
                $version = $cand
            }
        }
        Move-Item -LiteralPath $tempPath -Destination $destFull -Force
    } finally {
        [System.IO.File]::Delete($tempPath)
    }
}

$filename = Parse-FilenameFromUrl -Url $downloadUrl
$tag = if ($version) { "v$version" } else { "" }

if ($GitHubOutput -and $env:GITHUB_OUTPUT) {
    [string[]]$lines = @(
        "version=$version",
        "tag=$tag",
        "download_url=$downloadUrl",
        "filename=$filename",
        "installer_sha256=$sha256"
    )
    [System.IO.File]::AppendAllLines($env:GITHUB_OUTPUT, [string[]]$lines, [System.Text.UTF8Encoding]::new($false))
}

$result = [pscustomobject]@{
    version          = $version
    tag              = $tag
    download_url     = $downloadUrl
    filename         = $filename
    installer_sha256 = $sha256
}
$result | ConvertTo-Json -Compress
