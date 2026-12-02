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

.PARAMETER DownloadTo
    Optional destination file path to download the installer to.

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
    [switch]$SkipSignatureCheck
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

$downloadUrl = $OverrideUrl.Trim()
if ([string]::IsNullOrWhiteSpace($downloadUrl)) {
    $downloadUrl = Resolve-RedirectLocation -Url $FeedUrl
}

$version = Parse-VersionFromUrl -Url $downloadUrl
$filename = Parse-FilenameFromUrl -Url $downloadUrl
$sha256 = ""

if (-not [string]::IsNullOrWhiteSpace($DownloadTo)) {
    $destFull = $DownloadTo
    if (-not [System.IO.Path]::IsPathRooted($destFull)) {
        $destFull = Join-Path (Get-Location).Path $destFull
    }
    $destParent = Split-Path -Parent $destFull
    if ($destParent -and -not (Test-Path $destParent)) {
        New-Item -ItemType Directory -Force -Path $destParent | Out-Null
    }

    $curl = Get-Command "curl.exe" -ErrorAction SilentlyContinue
    if ($curl) {
        & $curl.Source -fSL --retry 3 --retry-delay 2 --connect-timeout 20 -o $destFull $downloadUrl
        if ($LASTEXITCODE -ne 0) {
            throw "curl.exe download failed with exit code $LASTEXITCODE"
        }
    } else {
        $prevProg = $ProgressPreference
        $ProgressPreference = "SilentlyContinue"
        try {
            Invoke-WebRequest -Uri $downloadUrl -OutFile $destFull -UseBasicParsing
        } finally {
            $ProgressPreference = $prevProg
        }
    }

    if (-not (Test-Path $destFull)) {
        throw "Downloaded installer missing at $destFull"
    }

    $sha256 = (Get-FileHash -Path $destFull -Algorithm SHA256).Hash

    if (-not $SkipSignatureCheck) {
        $sig = Get-AuthenticodeSignature -FilePath $destFull
        if ($sig.Status -ne "Valid" -or $sig.SignerCertificate.Subject -notmatch "NetEase") {
            throw "Downloaded installer failed NetEase Authenticode check (Status=$($sig.Status), Subject=$($sig.SignerCertificate.Subject))"
        }
    }

    if ([string]::IsNullOrWhiteSpace($version)) {
        $fvi = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($destFull)
        $cand = ($fvi.ProductVersion -replace '[,\s]+', '.').Trim('.')
        if (-not $cand -or $cand -eq "0.0.0.0") {
            $cand = ($fvi.FileVersion -replace '[,\s]+', '.').Trim('.')
        }
        if ($cand -and $cand -ne "0.0.0.0") {
            $version = $cand
        }
    }
}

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
