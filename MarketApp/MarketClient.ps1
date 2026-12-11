#Requires -Version 7.0

<#
.SYNOPSIS
    Reads local DeployR client and module version information.
.DESCRIPTION
    Shared by the market window and worker. Reads the module manifest and client
    file version without importing or executing the client. A standalone script
    module without a manifest has no declared module version.
.EXAMPLE
    . .\MarketClient.ps1
    Get-MarketClientInfo -ModulePath 'C:\ProgramData\DeployRMarket\Clients\example\PSModules\DeployR.Utility'
.NOTES
    Author: Copilot
    Created: 2026-12-10
    Change History:
    2026-12-10 - Read DeployR module and client versions for status and download tagging.
#>


function Get-MarketClientInfo {
    param(
        [Parameter(Mandatory)]
        [string]$ModulePath
    )

    $path = $ModulePath
    if (Test-Path -LiteralPath $path -PathType Container) {
        $path = Join-Path $path 'DeployR.Utility.psd1'
    }
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "DeployR.Utility was not found at '$path'. Set its module path or download the client."
    }
    $path = (Get-Item -LiteralPath $path).FullName
    $extension = [IO.Path]::GetExtension($path)
    if ($extension -notin @('.psd1', '.psm1')) { throw 'Select the DeployR.Utility manifest, script module, or module folder.' }
    $moduleVersion = $null
    if ($extension -eq '.psd1') {
        $manifest = Import-PowerShellDataFile -LiteralPath $path -ErrorAction Stop
        if (-not $manifest.ModuleVersion) { throw "The module manifest has no ModuleVersion: '$path'." }
        $moduleVersion = ([version]$manifest.ModuleVersion).ToString()
    }
    $moduleDirectory = Split-Path $path
    $modulesDirectory = Split-Path $moduleDirectory
    $clientRoot = Split-Path $modulesDirectory
    $clientVersion = $null
    if ((Split-Path $modulesDirectory -Leaf) -eq 'PSModules') {
        $assembly = Join-Path $clientRoot 'TwoPint.DeployR.ClientEngine.dll'
        if (Test-Path -LiteralPath $assembly -PathType Leaf) {
            $versionInfo = [Diagnostics.FileVersionInfo]::GetVersionInfo($assembly)
            if ($versionInfo.FileVersion) {
                $clientVersion = '{0}.{1}.{2}.{3}' -f $versionInfo.FileMajorPart, $versionInfo.FileMinorPart, $versionInfo.FileBuildPart, $versionInfo.FilePrivatePart
            }
        }
    }
    return [pscustomobject]@{
        modulePath = $path
        moduleVersion = $moduleVersion
        clientVersion = $clientVersion
    }
}
