#Requires -Version 7.0
#Requires -RunAsAdministrator

<#
.SYNOPSIS
    Selects step definitions from DeployRMarket, downloads their files, and imports them into DeployR.

.DESCRIPTION
    Downloads the DeployRMarket manifest first and presents its step definitions for multi-selection.
    Only after selection does the script download the selected step-definition JSON files, each
    selected definition's unique referenced content items, and the content files under those items.
    Referenced content is imported before its step definitions.

    Downloads are retained in a unique subdirectory under -DownloadPath. Importing uses -Force,
    which creates or updates the selected content items and step definitions in the connected local
    DeployR instance.

    Prerequisites: Windows PowerShell 7 or later, an elevated session, Out-GridView, internet access
    to GitHub, the DeployRService service, the DeployR.Utility module, and a local DeployR client
    passcode in the registry or D:\DeployRPasscode.txt.

.EXAMPLE
    .\Import-StepDefinitionsFromMarket.ps1

.EXAMPLE
    .\Import-StepDefinitionsFromMarket.ps1 -DownloadPath 'E:\DeployRImports'

.PARAMETER DownloadPath
    Parent directory for downloaded market exports. Each run creates a new subdirectory here.

.NOTES
    Author: Not specified
    Created: 2026-12-10
    Change History:
    2026-12-10 - Initial manifest-driven step-definition market importer.
    2026-12-10 - Support referenced content grouped in friendly-name folders.
#>

[CmdletBinding()]
param(
    [string]$DownloadPath = 'D:\DeployRGitHubImports'
)

$ErrorActionPreference = 'Stop'
$script:GitHubRepo = 'gwblok/DeployRMarket'
$script:GitHubBranch = 'main'
$script:GitHubHeaders = @{
    Accept = 'application/vnd.github+json'
    'User-Agent' = 'DeployRMarket-StepDefinitionImporter'
}

$manifestRepositoryPath = 'StepDefinitions/StepDefinitions.json'
$manifestUrlPath = ($manifestRepositoryPath -split '/' | ForEach-Object { [uri]::EscapeDataString($_) }) -join '/'
$manifestUrl = "https://raw.githubusercontent.com/$script:GitHubRepo/$script:GitHubBranch/$manifestUrlPath"

function ConvertTo-SafeRelativePath {
    param(
        [Parameter(Mandatory)]
        [string]$RelativePath
    )

    if ([string]::IsNullOrWhiteSpace($RelativePath) -or
        $RelativePath.StartsWith('/') -or
        $RelativePath.Contains('\') -or
        $RelativePath.Contains(':')) {
        throw "Invalid relative path in market manifest: '$RelativePath'"
    }

    $segments = $RelativePath -split '/'
    $invalidSegments = @(
        $segments | Where-Object {
            [string]::IsNullOrWhiteSpace($_) -or $_ -in @('.', '..')
        }
    )
    if ($segments.Count -eq 0 -or $invalidSegments.Count -gt 0) {
        throw "Invalid relative path in market manifest: '$RelativePath'"
    }

    foreach ($segment in $segments) {
        foreach ($invalidCharacter in [System.IO.Path]::GetInvalidFileNameChars()) {
            if ($segment.Contains([string]$invalidCharacter)) {
                throw "Invalid character in market manifest path: '$RelativePath'"
            }
        }
    }

    return ($segments -join '/')
}

function Join-PathUnderRoot {
    param(
        [Parameter(Mandatory)]
        [string]$RootPath,

        [Parameter(Mandatory)]
        [string]$RelativePath
    )

    $safeRelativePath = ConvertTo-SafeRelativePath -RelativePath $RelativePath
    $rootFullPath = [System.IO.Path]::GetFullPath($RootPath)
    $rootPrefix = $rootFullPath.TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar) +
        [System.IO.Path]::DirectorySeparatorChar
    $localPath = Join-Path -Path $RootPath -ChildPath ($safeRelativePath -replace '/', [System.IO.Path]::DirectorySeparatorChar)
    $fullLocalPath = [System.IO.Path]::GetFullPath($localPath)
    if (-not $fullLocalPath.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Resolved path is outside the download directory: '$RelativePath'"
    }

    return $fullLocalPath
}

function Get-EncodedGitHubPath {
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $safePath = ConvertTo-SafeRelativePath -RelativePath $Path
    return (($safePath -split '/') | ForEach-Object { [uri]::EscapeDataString($_) }) -join '/'
}

function Get-GitHubApiUrl {
    param(
        [Parameter(Mandatory)]
        [string]$RepositoryPath
    )

    $encodedPath = Get-EncodedGitHubPath -Path $RepositoryPath
    $encodedBranch = [uri]::EscapeDataString($script:GitHubBranch)
    return "https://api.github.com/repos/$script:GitHubRepo/contents/$encodedPath`?ref=$encodedBranch"
}

function Download-MarketFile {
    param(
        [Parameter(Mandatory)]
        [string]$RelativePath,

        [Parameter(Mandatory)]
        [string]$DestinationRoot
    )

    $safeRelativePath = ConvertTo-SafeRelativePath -RelativePath $RelativePath
    if (-not $safeRelativePath.StartsWith('StepDefJSONs/', [System.StringComparison]::OrdinalIgnoreCase) -and
        -not $safeRelativePath.StartsWith('StepDefRefContent/', [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to download a file outside the step-definition export folders: '$RelativePath'"
    }

    $encodedPath = Get-EncodedGitHubPath -Path "StepDefinitions/$safeRelativePath"
    $downloadUrl = "https://raw.githubusercontent.com/$script:GitHubRepo/$script:GitHubBranch/$encodedPath"
    $destinationPath = Join-PathUnderRoot -RootPath $DestinationRoot -RelativePath $safeRelativePath
    $destinationDirectory = Split-Path -Path $destinationPath -Parent
    New-Item -Path $destinationDirectory -ItemType Directory -Force | Out-Null

    Write-Host "Downloading $safeRelativePath" -ForegroundColor Cyan
    Invoke-WebRequest -Uri $downloadUrl -Headers $script:GitHubHeaders -OutFile $destinationPath -ErrorAction Stop
    return $destinationPath
}

function Download-MarketDirectory {
    param(
        [Parameter(Mandatory)]
        [string]$RepositoryPath,

        [Parameter(Mandatory)]
        [string]$BaseRepositoryPath,

        [Parameter(Mandatory)]
        [string]$DestinationRoot
    )

    $safeRepositoryPath = ConvertTo-SafeRelativePath -RelativePath $RepositoryPath
    $safeBaseRepositoryPath = ConvertTo-SafeRelativePath -RelativePath $BaseRepositoryPath
    $items = @(Invoke-RestMethod -Uri (Get-GitHubApiUrl -RepositoryPath $safeRepositoryPath) -Headers $script:GitHubHeaders -ErrorAction Stop)
    $downloadedCount = 0
    $basePrefix = "$safeBaseRepositoryPath/"

    foreach ($item in $items) {
        $itemPath = ConvertTo-SafeRelativePath -RelativePath ([string]$item.path)
        if (-not $itemPath.StartsWith($basePrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "GitHub returned an item outside the requested content folder: '$($item.path)'"
        }

        $relativeItemPath = $itemPath.Substring($basePrefix.Length)
        $destinationPath = Join-PathUnderRoot -RootPath $DestinationRoot -RelativePath $relativeItemPath
        if ($item.type -eq 'dir') {
            New-Item -Path $destinationPath -ItemType Directory -Force | Out-Null
            $downloadedCount += Download-MarketDirectory -RepositoryPath $itemPath -BaseRepositoryPath $safeBaseRepositoryPath -DestinationRoot $DestinationRoot
        }
        elseif ($item.type -eq 'file') {
            $destinationDirectory = Split-Path -Path $destinationPath -Parent
            New-Item -Path $destinationDirectory -ItemType Directory -Force | Out-Null
            Write-Host "Downloading $itemPath" -ForegroundColor Cyan
            $encodedItemPath = Get-EncodedGitHubPath -Path $itemPath
            $downloadUrl = "https://raw.githubusercontent.com/$script:GitHubRepo/$script:GitHubBranch/$encodedItemPath"
            Invoke-WebRequest -Uri $downloadUrl -Headers $script:GitHubHeaders -OutFile $destinationPath -ErrorAction Stop
            $downloadedCount++
        }
        else {
            throw "Unsupported GitHub item type '$($item.type)' at '$itemPath'."
        }
    }

    return $downloadedCount
}

# Read only the manifest before selection so the user can choose without downloading the exports.
Write-Host "Reading available step definitions from $script:GitHubRepo/$manifestRepositoryPath" -ForegroundColor Green
$manifestResponse = Invoke-WebRequest -Uri $manifestUrl -Headers $script:GitHubHeaders -ErrorAction Stop
$manifest = $manifestResponse.Content | ConvertFrom-Json -ErrorAction Stop
$availableStepDefinitions = @($manifest.stepDefinitions)
if ($availableStepDefinitions.Count -eq 0) {
    throw 'The DeployRMarket manifest does not contain any step definitions.'
}

$selectionItems = foreach ($definition in $availableStepDefinitions) {
    $definitionId = [string]$definition.id
    if ($definitionId -notmatch '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$') {
        throw "Invalid step-definition ID in market manifest: '$definitionId'"
    }

    $stepJsonPath = ConvertTo-SafeRelativePath -RelativePath ([string]$definition.jsonFile)
    if (-not $stepJsonPath.StartsWith('StepDefJSONs/', [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Invalid step-definition JSON path in market manifest: '$stepJsonPath'"
    }

    $contentReferences = @($definition.referencedContentItems | Where-Object { $_ })
    foreach ($reference in $contentReferences) {
        $contentId = [string]$reference.id
        if ($contentId -notmatch '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$') {
            throw "Invalid referenced content-item ID in market manifest: '$contentId'"
        }

        $contentFolder = ConvertTo-SafeRelativePath -RelativePath ([string]$reference.contentFolder)
        $metadataFile = ConvertTo-SafeRelativePath -RelativePath ([string]$reference.metadataFile)
        $contentParts = $contentFolder -split '/'
        $metadataParts = $metadataFile -split '/'
        if ($contentParts.Count -notin @(2, 3) -or
            $contentParts[0] -ne 'StepDefRefContent' -or
            $contentParts[-1] -ne $contentId -or
            $metadataParts.Count -ne $contentParts.Count -or
            ($metadataParts[0..($metadataParts.Count - 2)] -join '/') -ne ($contentParts[0..($contentParts.Count - 2)] -join '/') -or
            -not $metadataParts[-1].EndsWith('.json', [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "Invalid referenced content-item paths in the manifest for '$contentId'."
        }
    }

    $contentNames = @($contentReferences | ForEach-Object { [string]$_.name } | Sort-Object -Unique)
    $contentIds = @($contentReferences | ForEach-Object { [string]$_.id } | Sort-Object -Unique)
    [PSCustomObject]@{
        Name = [string]$definition.name
        Id = $definitionId
        ReferencedContent = $contentNames -join ', '
        ContentItemCount = $contentIds.Count
    }
}

$selectedItems = @(
    $selectionItems |
        Sort-Object -Property Name |
        Out-GridView -Title 'Select DeployRMarket step definitions to import (Ctrl+click for multiple)' -OutputMode Multiple
)
if ($selectedItems.Count -eq 0) {
    Write-Host 'No step definitions selected; nothing was downloaded or imported.' -ForegroundColor Yellow
    return
}

$selectedIds = @($selectedItems | ForEach-Object { [string]$_.Id })
$selectedStepDefinitions = @($availableStepDefinitions | Where-Object { $selectedIds -contains [string]$_.id })
$selectedContentItems = @{}
foreach ($definition in $selectedStepDefinitions) {
    foreach ($reference in @($definition.referencedContentItems | Where-Object { $_ })) {
        $contentId = [string]$reference.id
        if ($selectedContentItems.ContainsKey($contentId)) {
            if ($selectedContentItems[$contentId].metadataFile -ne $reference.metadataFile -or
                $selectedContentItems[$contentId].contentFolder -ne $reference.contentFolder) {
                throw "Conflicting manifest paths found for referenced content item '$contentId'."
            }
        }
        else {
            $selectedContentItems[$contentId] = $reference
        }
    }
}

$modulePath = 'C:\Program Files\2Pint Software\DeployR\Client\PSModules\DeployR.Utility'
if (-not (Test-Path -LiteralPath $modulePath -PathType Container)) {
    throw "DeployR.Utility module was not found at: $modulePath"
}

$deployRService = Get-Service -Name 'DeployRService' -ErrorAction Stop
if ($deployRService.Status -ne 'Running') {
    Write-Host 'Starting DeployRService.' -ForegroundColor Yellow
    Start-Service -Name 'DeployRService' -ErrorAction Stop
    $deployRService.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Running, [TimeSpan]::FromSeconds(30))
}

Import-Module -Name $modulePath -ErrorAction Stop
$registryPath = 'HKLM:\SOFTWARE\2Pint Software\DeployR\GeneralSettings'
$passcodePath = 'D:\DeployRPasscode.txt'
if (Test-Path -LiteralPath $registryPath) {
    $clientPasscode = (Get-ItemProperty -LiteralPath $registryPath -Name 'ClientPasscode' -ErrorAction Stop).ClientPasscode
}
elseif (Test-Path -LiteralPath $passcodePath -PathType Leaf) {
    $clientPasscode = (Get-Content -LiteralPath $passcodePath -Raw -ErrorAction Stop).Trim()
}
else {
    throw "Cannot find the DeployR client passcode in the registry or $passcodePath"
}
if ([string]::IsNullOrWhiteSpace([string]$clientPasscode)) {
    throw 'The DeployR client passcode is empty.'
}
Connect-DeployR -Passcode $clientPasscode -ErrorAction Stop

# Give each run a clean download tree without deleting earlier downloads.
New-Item -Path $DownloadPath -ItemType Directory -Force | Out-Null
$runFolderName = 'StepDefinitionsFromMarket-{0}-{1}' -f (Get-Date -Format 'yyyyMMdd-HHmmss'), ([guid]::NewGuid().ToString('N').Substring(0, 8))
$downloadRoot = Join-Path -Path $DownloadPath -ChildPath $runFolderName
New-Item -Path $downloadRoot -ItemType Directory -ErrorAction Stop | Out-Null

$downloadedFileCount = 0
foreach ($definition in $selectedStepDefinitions) {
    $null = Download-MarketFile -RelativePath ([string]$definition.jsonFile) -DestinationRoot $downloadRoot
    $downloadedFileCount++
}

foreach ($contentId in @($selectedContentItems.Keys | Sort-Object)) {
    $reference = $selectedContentItems[$contentId]
    $metadataLocalPath = Download-MarketFile -RelativePath ([string]$reference.metadataFile) -DestinationRoot $downloadRoot
    $downloadedFileCount++
    $contentLocalPath = Join-PathUnderRoot -RootPath $downloadRoot -RelativePath ([string]$reference.contentFolder)
    $repositoryContentPath = "StepDefinitions/$($reference.contentFolder)"
    New-Item -Path $contentLocalPath -ItemType Directory -Force | Out-Null
    $downloadedFileCount += Download-MarketDirectory -RepositoryPath $repositoryContentPath -BaseRepositoryPath $repositoryContentPath -DestinationRoot $contentLocalPath

    $contentMetadata = Get-Content -LiteralPath $metadataLocalPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ([string]$contentMetadata.id -ne $contentId) {
        throw "Downloaded content-item metadata ID does not match '$contentId'."
    }
}

foreach ($definition in $selectedStepDefinitions) {
    $stepJsonPath = Join-PathUnderRoot -RootPath $downloadRoot -RelativePath ([string]$definition.jsonFile)
    $stepJson = Get-Content -LiteralPath $stepJsonPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ([string]$stepJson.id -ne [string]$definition.id) {
        throw "Downloaded step-definition JSON ID does not match '$($definition.id)'."
    }
}

Write-Host "Downloaded $downloadedFileCount file(s) for $($selectedStepDefinitions.Count) selected step definition(s)." -ForegroundColor Green
Write-Host 'Importing referenced content items before step definitions.' -ForegroundColor Yellow

foreach ($contentId in @($selectedContentItems.Keys | Sort-Object)) {
    $metadataPath = Join-PathUnderRoot -RootPath $downloadRoot -RelativePath ([string]$selectedContentItems[$contentId].metadataFile)
    Write-Host "Importing content item: $($selectedContentItems[$contentId].name) | $contentId" -ForegroundColor Cyan
    Import-DeployRContentItem -SourceFile $metadataPath -Force -ErrorAction Stop | Out-Null
}

foreach ($definition in $selectedStepDefinitions) {
    $stepJsonPath = Join-PathUnderRoot -RootPath $downloadRoot -RelativePath ([string]$definition.jsonFile)
    Write-Host "Importing step definition: $($definition.name) | $($definition.id)" -ForegroundColor Cyan
    Import-DeployRStepDefinition -SourceFile $stepJsonPath -Force -ErrorAction Stop | Out-Null
}

Write-Host "Import completed. Downloaded files are retained at: $downloadRoot" -ForegroundColor Green