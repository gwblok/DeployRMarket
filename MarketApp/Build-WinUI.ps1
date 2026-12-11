#Requires -Version 7.0

<#
.SYNOPSIS
    Publishes the portable x64 WinUI 3 edition of DeployR Market.
.DESCRIPTION
    Requires Windows x64, a .NET 10 SDK, and NuGet access. Restores build packages
    and publishes the .NET and Windows App SDK runtimes beside the executable.
    Includes dependency license/notice files. Does not install the application
    or modify the PowerShell/WPF edition.
.PARAMETER OutputDirectory
    Absolute destination for the complete portable release folder.
.PARAMETER DotNetPath
    Optional dotnet executable. Otherwise prefers the user-local DeployR Market
    build tools SDK, then dotnet on PATH.
.EXAMPLE
    .\Build-WinUI.ps1
.NOTES
    Author: Copilot
    Created: 2026-12-11
    Change History:
    2026-12-11 - Build the self-contained unpackaged WinUI 3 application.
#>

[CmdletBinding()]
param(
    [string]$OutputDirectory = (Join-Path $PSScriptRoot 'WinUI\artifacts\win-x64'),
    [string]$DotNetPath
)

$ErrorActionPreference = 'Stop'
if (-not [IO.Path]::IsPathFullyQualified($OutputDirectory)) { throw 'OutputDirectory must be an absolute path.' }
if (-not $DotNetPath) {
    $localSdk = Join-Path $env:LOCALAPPDATA 'DeployRMarket\BuildTools\dotnet\dotnet.exe'
    $DotNetPath = if (Test-Path -LiteralPath $localSdk) { $localSdk } else { (Get-Command dotnet.exe -ErrorAction Stop).Source }
}
if (-not (Test-Path -LiteralPath $DotNetPath -PathType Leaf)) { throw "dotnet was not found at '$DotNetPath'." }
$sdks = & $DotNetPath --list-sdks
if ($LASTEXITCODE -ne 0 -or -not ($sdks -match '^10\.')) { throw 'Install a .NET 10 SDK before building the WinUI app.' }

# Bundle the native and managed runtimes; keep the worker scripts alongside the EXE.
& $DotNetPath publish (Join-Path $PSScriptRoot 'WinUI\DeployRMarket.WinUI.csproj') -c Release -p:Platform=x64 -r win-x64 --self-contained true -o $OutputDirectory --nologo
if ($LASTEXITCODE -ne 0) { throw 'The WinUI publish failed. Review the build output above.' }
foreach ($file in @('DeployRMarket.exe', 'DeployRMarket.pri', 'Worker\MarketWorker.ps1', 'Worker\MarketClient.ps1')) {
    if (-not (Test-Path -LiteralPath (Join-Path $OutputDirectory $file) -PathType Leaf)) { throw "Publish is missing '$file'." }
}

# Retain the licenses and third-party notices that accompany redistributed runtimes.
$assets = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'WinUI\obj\project.assets.json') -Raw | ConvertFrom-Json
$packagePaths = @($assets.libraries.PSObject.Properties | Where-Object { $_.Value.type -eq 'package' } | ForEach-Object { $_.Value.path })
foreach ($dependency in $assets.project.frameworks.PSObject.Properties.Value.downloadDependencies) {
    $version = $dependency.version.Trim([char[]]'[]').Split(',')[0].Trim()
    $packagePaths += "$($dependency.name.ToLowerInvariant())/$version"
}
foreach ($relative in ($packagePaths | Sort-Object -Unique)) {
    $relative = $relative.Replace('/', '\')
    $package = $assets.packageFolders.PSObject.Properties.Name |
        ForEach-Object { Join-Path $_ $relative } |
        Where-Object { Test-Path -LiteralPath $_ -PathType Container } | Select-Object -First 1
    if (-not $package) { throw "Cannot find restored package '$relative' to collect its license notices." }
    $notices = @(Get-ChildItem -LiteralPath $package -File | Where-Object { $_.Name -match '^(LICENSE|NOTICE|THIRD[-_. ]PARTY[-_. ]NOTICES)' })
    if ($notices.Count) {
        $destination = Join-Path $OutputDirectory "ThirdPartyNotices\$relative"
        New-Item -ItemType Directory -Path $destination -Force | Out-Null
        $notices | Copy-Item -Destination $destination -Force
    }
}
Copy-Item -LiteralPath (Join-Path (Split-Path $PSScriptRoot) 'LICENSE') -Destination (Join-Path $OutputDirectory 'LICENSE.txt') -Force
Write-Host "Portable WinUI app: $(Join-Path $OutputDirectory 'DeployRMarket.exe')"
