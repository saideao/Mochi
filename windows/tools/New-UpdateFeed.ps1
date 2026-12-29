#requires -Version 5.1
using namespace System.IO
using namespace System.Security.Cryptography

[CmdletBinding(DefaultParameterSetName='Sign', PositionalBinding=$false)]
param(
    [Parameter(Mandatory, ParameterSetName='Create')][switch]$GenerateKey,
    [Parameter(Mandatory, ParameterSetName='Test')][switch]$TestOnly,
    [Parameter(Mandatory, ParameterSetName='Create')]
    [Parameter(Mandatory, ParameterSetName='Sign')]
    [ValidateNotNullOrEmpty()][string]$KeyFile,
    [Parameter(Mandatory, ParameterSetName='Test')]
    [Parameter(Mandatory, ParameterSetName='Sign')]
    [ValidateNotNullOrEmpty()][string]$Exe,
    [Parameter(Mandatory, ParameterSetName='Test')]
    [Parameter(Mandatory, ParameterSetName='Sign')]
    [ValidateNotNullOrEmpty()][string]$Url,
    [Parameter(Mandatory, ParameterSetName='Test')]
    [Parameter(Mandatory, ParameterSetName='Sign')]
    [ValidateNotNullOrEmpty()][string]$OutFile
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSEdition -eq 'Desktop') {
    Add-Type -AssemblyName System.Security
} elseif (!$IsWindows) { throw 'Run this script on Windows.' }
if (($PSCmdlet.ParameterSetName -eq 'Create' -and !$GenerateKey) -or
    ($PSCmdlet.ParameterSetName -eq 'Test' -and !$TestOnly)) {
    throw 'Specify -GenerateKey or -TestOnly explicitly.'
}

function ConvertTo-FeedHex([byte[]]$Bytes) {
    [BitConverter]::ToString($Bytes).Replace('-', '').ToLowerInvariant()
}

function Write-NewFile([string]$Path, [byte[]]$Data) {
    # Never truncate a previous release, executable or key.
    $stream = [File]::Open($Path, [FileMode]::CreateNew, [FileAccess]::Write, [FileShare]::None)
    try { $stream.Write($Data, 0, $Data.Length) }
    finally { $stream.Dispose() }
}

if (!$TestOnly) {
    if ($KeyFile -notmatch '^[a-z]:[\\/][^:]+$') {
        throw 'Provide an absolute local path to a private key outside the repository.'
    }
    $keyPath = [Path]::GetFullPath($KeyFile)
    $root = [Directory]::GetParent($PSScriptRoot).FullName
    $dir = [Directory]::GetParent($keyPath)
    if (!$dir -or !$dir.Exists) { throw 'Create the private directory first.' }
    while ($dir) {
        if ($dir.FullName -eq $root -or ($dir.Attributes -band [FileAttributes]::ReparsePoint)) {
            throw 'Choose a private key directory outside the repository without links or junctions.'
        }
        $dir = $dir.Parent
    }
    if (!$GenerateKey -and ([File]::GetAttributes($keyPath) -band [FileAttributes]::ReparsePoint)) {
        throw 'Use the private key directly, without a symbolic link.'
    }
}

if (!$GenerateKey) {
    $uri = $null
    if ($Url.Length -gt 16384 -or $Url -cnotmatch '\Ahttps://[\x21-\x7e]+\z' -or
        $Url -match '[#\\]|%(?![0-9a-f]{2})|^https://[^/?]*[@%]|^https://[^/?]*:(?:/|\?|$)' -or
        ![Uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$uri) -or !$uri.Host -or
        !$uri.Port -or $uri.UserInfo -or $uri.Fragment -or $uri.AbsolutePath.EndsWith('.zip', [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Use a direct HTTPS URL for Mochi.exe with no credentials or fragment.'
    }
    $outputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutFile)
    $program = (Resolve-Path -LiteralPath $Exe).ProviderPath
    $file = [File]::Open($program, [FileMode]::Open, [FileAccess]::Read, [FileShare]::Read)
    try {
        if ($file.Length -gt 64MB) { throw 'The update client accepts executables up to 64 MiB.' }
        $info = [Diagnostics.FileVersionInfo]::GetVersionInfo($program)
        if (!$info.FileVersion -or $info.FilePrivatePart -ne 0 -or $info.OriginalFilename -ine 'Mochi.exe') {
            throw 'Expected a Mochi.exe release with a three-part FileVersion.'
        }
        $version = "$($info.FileMajorPart).$($info.FileMinorPart).$($info.FileBuildPart)"
        $hash = (Get-FileHash -InputStream $file -Algorithm SHA256).Hash.ToLowerInvariant()
    } finally { $file.Dispose() }
}

$signer = $null
$raw = $null
try {
    if ($TestOnly -or $GenerateKey) {
        # An unnamed CNG key is ephemeral. Only -GenerateKey exports it.
        $signer = [ECDsaCng]::new(256)
    } else {
        $raw = [ProtectedData]::Unprotect([File]::ReadAllBytes($keyPath), $null, [DataProtectionScope]::CurrentUser)
        $key = [CngKey]::Import($raw, [CngKeyBlobFormat]::EccPrivateBlob)
        try { $signer = [ECDsaCng]::new($key) }
        finally { $key.Dispose() }
    }
    if ($signer.Key.Algorithm.Algorithm -cne 'ECDSA_P256') { throw 'Expected an ECDSA P-256 signing key.' }
    $q = $signer.ExportParameters($false).Q
    $publicKey = ConvertTo-FeedHex ($q.X + $q.Y)
    if ($GenerateKey) {
        $raw = $signer.Key.Export([CngKeyBlobFormat]::EccPrivateBlob)
        $protected = [ProtectedData]::Protect($raw, $null, [DataProtectionScope]::CurrentUser)
        Write-NewFile $keyPath $protected
        return [pscustomobject]@{ PublicKey = $publicKey }
    }

    $utf8 = [Text.UTF8Encoding]::new($false)
    $payload = $utf8.GetBytes((@('Mochi-Windows-x64', $version, $Url, $hash, '') -join [char]10))
    # ECDsaCng's byte-array overload uses IEEE P1363, with 32 bytes each for r and s.
    $signature = $signer.SignData($payload, [HashAlgorithmName]::SHA256)
    if ($signature.Length -ne 64 -or !$signer.VerifyData($payload, $signature, [HashAlgorithmName]::SHA256)) {
        throw 'Signature verification failed.'
    }
    $manifest = [ordered]@{
        version = $version
        url = $Url
        sha256 = $hash
        signature = ConvertTo-FeedHex $signature
    } | ConvertTo-Json -Compress
    Write-NewFile $outputPath ($utf8.GetBytes($manifest))
    [pscustomobject]@{ PublicKey = $publicKey; Version = $version; Sha256 = $hash; OutFile = $outputPath; TestOnly = [bool]$TestOnly }
} finally {
    if ($null -ne $raw) { [Array]::Clear($raw, 0, $raw.Length) }
    if ($null -ne $signer) { $signer.Dispose() }
}
