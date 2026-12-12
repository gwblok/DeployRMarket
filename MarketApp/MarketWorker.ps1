#Requires -Version 7.0

<#
.SYNOPSIS
    Performs catalog, client setup, imports, and content metadata edits for DeployR Market.
.DESCRIPTION
    This helper is launched by MarketApp.ps1. Client setup downloads and extracts
    the server's x64 client WIM and requires administrator rights. Imports connect
    to the configured server and can replace existing items after confirmation in
    the app. Session mode retains authentication in a background process. Passcodes
    are received through standard input and are not saved. Confirmed metadata edits
    change tags/status on explicitly selected items/versions without uploading
    content or regenerating boot images; partial updates are reported per target.
.PARAMETER Action
    Operation to perform.
.PARAMETER WorkDirectory
    Directory containing the request, result, and log files.
.PARAMETER Session
    In-memory connection state shared between operations in session mode.
.PARAMETER ConnectionPasscode
    Passcode supplied in memory by session mode. Standalone operations read it
    from standard input when this parameter is omitted.
.EXAMPLE
    pwsh -NoProfile -File .\MarketWorker.ps1 -Action Refresh -WorkDirectory C:\Temp\MarketRun
.NOTES
    Author: Copilot
    Created: 2026-12-10
    Change History:
    2026-12-10 - Initial market operations.
    2026-12-10 - Verify server connections and store downloaded clients in version-named folders.
    2026-12-11 - Keep authenticated connections in a persistent worker session.
    2026-12-11 - Distinguish forbidden imports from failed server connections.
    2026-12-11 - Reuse referenced content when its metadata and version hashes already match.
    2026-12-11 - Scan import conflicts and require approvals before explicit create/update operations.
    2026-12-11 - Expose read-only local client information to the WinUI front end.
    2026-12-11 - Browse custom server steps, content items, and Windows x64 boot-image references.
    2026-12-11 - Show item and version tags when browsing full content-item metadata.
    2026-12-11 - Activate selected versions and bulk-edit content tags/status with stale checks and per-target results.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Refresh', 'SetupClient', 'ClientInfo', 'Connect', 'Inventory', 'EditInventory', 'EditContent', 'Preflight', 'Import', 'Session')]
    [string]$Action,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$WorkDirectory,

    [hashtable]$Session,

    [AllowEmptyString()]
    [string]$ConnectionPasscode
)

$ErrorActionPreference = 'Stop'
$persistent = $PSBoundParameters.ContainsKey('Session')
if ($null -eq $Session) { $Session = @{} }
$passcode = if ($PSBoundParameters.ContainsKey('ConnectionPasscode')) { $ConnectionPasscode } else { $null }
. (Join-Path $PSScriptRoot 'MarketClient.ps1')
$logPath = Join-Path $WorkDirectory 'activity.log'
$resultPath = Join-Path $WorkDirectory 'result.json'
$headers = @{ 'User-Agent' = 'DeployRMarketApp'; Accept = 'application/vnd.github+json' }
$repoRoot = 'https://raw.githubusercontent.com/gwblok/DeployRMarket/main/StepDefinitions'
$apiRoot = 'https://api.github.com/repos/gwblok/DeployRMarket/contents'
$importContext = $null

function Write-Activity {
    param([string]$Message)
    Add-Content -LiteralPath $logPath -Value ("{0} {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message) -Encoding utf8
}

function Get-SafePath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path) -or $Path.StartsWith('/') -or $Path.Contains('\') -or $Path.Contains(':')) {
        throw "Invalid market path: '$Path'."
    }
    $segments = $Path -split '/'
    foreach ($segment in $segments) {
        if ([string]::IsNullOrWhiteSpace($segment) -or $segment -in @('.', '..') -or
            $segment.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or
            $segment.EndsWith('.') -or $segment.EndsWith(' ')) {
            throw "Invalid market path: '$Path'."
        }
    }
    return ($segments -join '/')
}

function Get-EncodedPath {
    param([string]$Path)
    return (((Get-SafePath $Path) -split '/' | ForEach-Object { [uri]::EscapeDataString($_) }) -join '/')
}

function Get-LocalPath {
    param([string]$Root, [string]$RelativePath)
    $safe = Get-SafePath $RelativePath
    $fullRoot = [IO.Path]::GetFullPath($Root).TrimEnd('\') + '\'
    $fullPath = [IO.Path]::GetFullPath((Join-Path $Root ($safe -replace '/', '\')))
    if (-not $fullPath.StartsWith($fullRoot, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Path is outside the download folder: '$RelativePath'."
    }
    return $fullPath
}

function Save-MarketFile {
    param([string]$RelativePath, [string]$Root)
    $safe = Get-SafePath $RelativePath
    if (-not $safe.StartsWith('StepDefJSONs/', [StringComparison]::OrdinalIgnoreCase) -and
        -not $safe.StartsWith('StepDefRefContent/', [StringComparison]::OrdinalIgnoreCase)) {
        throw "Unexpected market file path: '$safe'."
    }
    $destination = Get-LocalPath $Root $safe
    New-Item -ItemType Directory -Path (Split-Path $destination) -Force | Out-Null
    Write-Activity "Downloading $safe"
    Invoke-WebRequest -Uri "$repoRoot/$(Get-EncodedPath $safe)" -Headers $headers -OutFile $destination -TimeoutSec 300
    return $destination
}

function Save-ContentDirectory {
    param([string]$RepositoryPath, [string]$ContentRoot, [string]$DestinationRoot)
    $encoded = Get-EncodedPath $RepositoryPath
    $items = @(Invoke-RestMethod -Uri "$apiRoot/$encoded`?ref=main" -Headers $headers -TimeoutSec 60)
    if ($items.Count -eq 0) { throw "The content folder '$RepositoryPath' is empty or unavailable." }
    foreach ($item in $items) {
        $path = Get-SafePath ([string]$item.path)
        if (-not $path.StartsWith("$ContentRoot/", [StringComparison]::OrdinalIgnoreCase)) {
            throw "Unexpected GitHub content path: '$path'."
        }
        if ($item.type -eq 'dir') {
            Save-ContentDirectory -RepositoryPath $path -ContentRoot $ContentRoot -DestinationRoot $DestinationRoot
        }
        elseif ($item.type -eq 'file') {
            $relative = $path.Substring('StepDefinitions/'.Length)
            $null = Save-MarketFile -RelativePath $relative -Root $DestinationRoot
        }
        else {
            throw "Unsupported GitHub content type '$($item.type)' at '$path'."
        }
    }
}

function Get-ServerUrl {
    param([string]$Value)
    $url = $null
    if (-not [uri]::TryCreate($Value, [UriKind]::Absolute, [ref]$url) -or
        $url.Scheme -ne 'https' -or $url.UserInfo -or $url.Query -or $url.Fragment -or $url.AbsolutePath -ne '/') {
        throw 'Enter an HTTPS server URL without credentials, a path, query, or fragment.'
    }
    return $url.GetLeftPart([UriPartial]::Authority)
}

function Get-HttpStatusCode {
    param([Exception]$Exception)
    $current = $Exception
    while ($null -ne $current) {
        if ($current -is [Net.Http.HttpRequestException] -and $null -ne $current.StatusCode) {
            return [int]$current.StatusCode
        }
        if ($current.PSObject.Properties['Response'] -and $null -ne $current.Response -and
            $current.Response.PSObject.Properties['StatusCode']) {
            return [int]$current.Response.StatusCode
        }
        $current = $current.InnerException
    }
    # DeployR.Utility may wrap HTTP errors as strings, discarding the typed response.
    if ($Exception.Message -match '\b(?<status>403|404)\s*\((?:Forbidden|Not Found)\)') { return [int]$Matches.status }
    return $null
}

function ConvertTo-ComparableContent {
    param([AllowNull()][object]$Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [array]) {
        $items = [object[]]::new($Value.Length)
        for ($i = 0; $i -lt $Value.Length; $i++) {
            $items[$i] = ConvertTo-ComparableContent -Value $Value[$i]
        }
        return ,$items
    }
    if ($Value -is [pscustomobject]) {
        $properties = [ordered]@{}
        foreach ($property in ($Value.PSObject.Properties | Sort-Object Name)) {
            # Preserve local labels and source notes when the content and its configuration match.
            if ($property.Name -in @('createdDate', 'lastModifiedDate', 'versionsCount', 'name', 'description', 'tags')) { continue }
            $properties[$property.Name] = ConvertTo-ComparableContent -Value $property.Value
        }
        return $properties
    }
    return $Value
}

function Test-ContentAlreadyCurrent {
    param([object]$Expected, [object]$Existing)
    if ($null -eq $Existing -or -not $Expected.versions) { return $false }
    foreach ($version in @($Expected.versions)) {
        if ([string]::IsNullOrWhiteSpace([string]$version.hash) -or $null -eq $version.contentSize) { return $false }
    }
    $expectedJson = ConvertTo-ComparableContent -Value $Expected | ConvertTo-Json -Depth 50 -Compress
    $existingJson = ConvertTo-ComparableContent -Value $Existing | ConvertTo-Json -Depth 50 -Compress
    return $expectedJson -ceq $existingJson
}

function Connect-MarketServer {
    param([string]$Server, [string]$ModulePath, [string]$Passcode)
    if ($Session.server -eq $Server -and $Session.modulePath -eq $ModulePath) {
        Write-Activity "Reusing authenticated connection to $Server."
    }
    else {
        $Session.Clear()
        Write-Activity "Connecting to $Server."
        Import-Module -Name $ModulePath -Global -ErrorAction Stop
        if ([string]::IsNullOrWhiteSpace($Passcode)) {
            Connect-DeployR -Url $Server -ErrorAction Stop | Out-Null
        }
        else {
            Connect-DeployR -Url $Server -Passcode $Passcode -ErrorAction Stop | Out-Null
        }
    }
    # Check that the retained authentication still works without triggering sign-in again.
    try {
        $Session.stepDefinitions = @(Get-DeployRMetadata -Type StepDefinition -ErrorAction Stop | Where-Object { $_ })
    }
    catch {
        $Session.Clear()
        throw "Server access could not be verified. Select Connect to sign in again. $($_.Exception.Message)"
    }
    $Session.server = $Server
    $Session.modulePath = $ModulePath
    $Session.checkedAt = [DateTimeOffset]::UtcNow.ToString('o')
}

function New-ImportPlanItem {
    param([string]$Type, [object]$Expected, [string]$SourceFile, [object[]]$Inventory, [string[]]$References = @())
    $existing = @($Inventory | Where-Object { [string]$_.id -eq [string]$Expected.id })
    if ($existing.Count -gt 1) { throw "The server returned duplicate IDs for '$($Expected.id)'." }
    $nameMatches = @($Inventory | Where-Object {
        ([string]$_.name).Trim() -eq ([string]$Expected.name).Trim() -and [string]$_.id -ne [string]$Expected.id
    } | Select-Object id, name | Sort-Object id)
    $action = if ($existing.Count) { 'Update' } else { 'Create' }
    if ($Type -eq 'ContentItem' -and $existing.Count) {
        $detail = Get-DeployRMetadata -Type ContentItem -Id $Expected.id -ErrorAction Stop
        if (Test-ContentAlreadyCurrent -Expected $Expected -Existing $detail) { $action = 'Reuse' }
    }
    return [pscustomobject]@{
        key = "$Type/$($Expected.id)"
        type = $Type
        id = [string]$Expected.id
        name = [string]$Expected.name
        sourceFile = $SourceFile
        expected = $Expected
        action = $action
        exists = $existing.Count -eq 1
        existingName = if ($existing.Count) { [string]$existing[0].name } else { '' }
        nameMatches = $nameMatches
        references = @($References)
    }
}

function Get-MarketInventory {
    param(
        [ValidateSet('steps', 'content', 'boot')][string]$Section,
        [string]$ContentId
    )

    $items = switch ($Section) {
        'steps' {
            foreach ($step in @($Session.stepDefinitions | Where-Object { $_.readOnly -ne $true } | Sort-Object name)) {
                @{
                    id = [string]$step.id; name = [string]$step.name
                    summary = [string]$step.typeName
                    details = [string]$step.description
                    references = @()
                }
            }
        }
        'content' {
            $contentItems = if ($ContentId) {
                Get-DeployRMetadata -Type ContentItem -Id $ContentId -ErrorAction Stop
            }
            else {
                Get-DeployRMetadata -Type ContentItem -ErrorAction Stop
            }
            foreach ($content in @($contentItems | Where-Object { $_ } | Sort-Object name)) {
                $tags = @($content.tags | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
                @{
                    id = [string]$content.id; name = [string]$content.name
                    summary = "$($content.contentItemType) | $($content.contentItemPurpose)"
                    details = @(
                        [string]$content.description
                        "Content item tags: $(if ($tags.Count) { $tags -join ', ' } else { 'None' })"
                    ) -join "`n`n"
                    references = @()
                    versions = @($content.versions | Where-Object { $_ } | Sort-Object versionNo -Descending | ForEach-Object {
                        @{
                            contentId = [string]$content.id; name = [string]$content.name
                            versionNo = [int]$_.versionNo; status = [string]$_.status; tags = @($_.tags | Where-Object { $_ })
                        }
                    })
                }
            }
        }
        'boot' {
            $images = @(Get-DeployRMetadata -Type BootImage -ErrorAction Stop |
                Where-Object { $_.platform -eq 'Windows' -and $_.architecture -eq 'x64' } | Sort-Object name)
            $contentItems = @(Get-DeployRMetadata -Type ContentItem -ErrorAction Stop | Where-Object { $_ })
            $referenceFields = [ordered]@{
                certificateContentItem = 'Certificate'
                driversContentItem = 'Drivers'
                stifleRClientContentItem = 'StifleR client'
                winREContentItem = 'Windows recovery environment'
                extraFilesContentItem = 'Extra files'
            }
            foreach ($image in $images) {
                $references = @(
                    foreach ($field in $referenceFields.Keys) {
                        $value = [string]$image.$field
                        $contentId = ''
                        $version = ''
                        $name = 'Not set'
                        if (-not [string]::IsNullOrWhiteSpace($value)) {
                            $parts = $value -split ':', 2
                            $contentId = $parts[0]
                            $version = if ($parts.Count -eq 2) { $parts[1] } else { '' }
                            $match = $contentItems | Where-Object { [string]$_.id -eq $contentId } | Select-Object -First 1
                            $name = if ($match) { [string]$match.name } else { "Unavailable content item ($contentId)" }
                        }
                        @{ label = $referenceFields[$field]; id = $contentId; name = $name; version = $version }
                    }
                )
                @{
                    id = [string]$image.id; name = [string]$image.name
                    summary = "$($image.architecture) | $($image.platform) | $($image.status)"
                    details = @(
                        [string]$image.description
                        "Architecture: $($image.architecture)"
                        "Platform: $($image.platform)"
                        "Status: $($image.status)"
                        "Relative path: $($image.relativePath)"
                        "Last generation status: $($image.lastGenerationStatus)"
                    ) -join "`n`n"
                    references = $references
                }
            }
        }
    }
    return @{ section = $Section; items = @($items | Where-Object { $_ }) }
}

function Get-ContentEditTargets {
    foreach ($content in @(Get-DeployRMetadata -Type ContentItem -ErrorAction Stop | Where-Object { $_ } | Sort-Object name)) {
        Write-Activity "Loading editable metadata for $($content.name)."
        $detail = Get-DeployRMetadata -Type ContentItem -Id $content.id -ErrorAction Stop
        if ([string]$detail.id -ne [string]$content.id) { throw 'The server returned a different content item.' }
        @{ contentId = [string]$detail.id; name = [string]$detail.name; versionNo = $null; status = ''; tags = @($detail.tags | Where-Object { $_ }) }
        foreach ($version in @($detail.versions | Where-Object { $_ } | Sort-Object versionNo -Descending)) {
            @{
                contentId = [string]$detail.id; name = [string]$detail.name; versionNo = [int]$version.versionNo
                status = [string]$version.status; tags = @($version.tags | Where-Object { $_ })
            }
        }
    }
}

function Get-ComparableTags {
    param([object[]]$Tags)
    return (ConvertTo-Json -InputObject @($Tags | Where-Object { $_ } | Sort-Object -CaseSensitive -Unique) -Compress)
}

function Invoke-ContentMetadataEdit {
    param([object]$Request)

    if ($Request.confirmed -isnot [bool] -or -not $Request.confirmed) { throw 'Confirm the metadata changes before applying them.' }
    $status = [string]$Request.status
    $tagMode = [string]$Request.tagMode
    if ($status -notin @('', 'Active', 'In_Development', 'Deprecated')) { throw 'Invalid version status.' }
    if ($tagMode -notin @('None', 'Add', 'Remove', 'Replace', 'Clear')) { throw 'Invalid tag operation.' }
    $tags = @($Request.tags | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ } | Select-Object -Unique)
    if ($tagMode -in @('Add', 'Remove', 'Replace') -and $tags.Count -eq 0) { throw 'Specify at least one tag, or choose Clear to remove all tags.' }
    if (-not $status -and $tagMode -eq 'None') { throw 'Choose a status or tag change.' }
    $targets = @($Request.targets | Where-Object { $_ })
    if ($targets.Count -eq 0) { throw 'Select content items or versions to edit.' }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $changes = @(
        foreach ($target in $targets) {
            $id = [guid]::Empty
            if (-not [guid]::TryParse([string]$target.contentId, [ref]$id)) { throw 'Invalid content-item ID.' }
            $isVersion = $null -ne $target.versionNo
            $version = 0
            if ($isVersion -and (-not [int]::TryParse([string]$target.versionNo, [ref]$version) -or $version -lt 1)) { throw 'Invalid content version number.' }
            if (-not $isVersion -and $tagMode -eq 'None') { throw 'Status changes apply to explicitly selected versions, not content-item rows.' }
            $key = "$id/$(if ($isVersion) { $version } else { 'item' })"
            if (-not $seen.Add($key)) { throw "Duplicate metadata target: $key." }
            $type = if ($isVersion) { 'ContentItemVersion' } else { 'ContentItem' }
            $lookup = @{ Type = $type; Id = $id.ToString(); ErrorAction = 'Stop' }
            if ($isVersion) { $lookup.Version = $version }
            $current = Get-DeployRMetadata @lookup
            if ($null -eq $current -or
                ($isVersion -and ([string]$current.contentItemId -ne $id.ToString() -or [int]$current.versionNo -ne $version)) -or
                (-not $isVersion -and [string]$current.id -ne $id.ToString())) { throw "The server did not return the selected target $key." }
            if (($tagMode -ne 'None' -and (Get-ComparableTags $current.tags) -cne (Get-ComparableTags $target.tags)) -or
                ($isVersion -and $status -and [string]$current.status -cne [string]$target.status)) {
                throw "Metadata for $key changed since it was loaded. Refresh and review the selection again. No changes were made."
            }
            $updatedTags = @($current.tags | Where-Object { $_ })
            switch ($tagMode) {
                'Add' { $updatedTags = @(@($updatedTags) + @($tags) | Select-Object -Unique) }
                'Remove' { $updatedTags = @($updatedTags | Where-Object { $_ -notin $tags }) }
                'Replace' { $updatedTags = @($tags) }
                'Clear' { $updatedTags = @() }
            }
            $changed = ($tagMode -ne 'None' -and (Get-ComparableTags $current.tags) -cne (Get-ComparableTags $updatedTags)) -or
                ($isVersion -and $status -and [string]$current.status -cne $status)
            if ($tagMode -ne 'None') { $current | Add-Member -NotePropertyName tags -NotePropertyValue $updatedTags -Force }
            if ($isVersion -and $status) { $current.status = $status }
            # Version metadata belongs to its own endpoint, never an item-tag PUT with stale nested versions.
            if (-not $isVersion) { $current.PSObject.Properties.Remove('versions') }
            @{
                key = $key; type = $type; lookup = $lookup; object = $current; changed = $changed
                tags = $updatedTags; checkStatus = ($isVersion -and $status)
            }
        }
    )
    # Validate every selected target before the first write. Each PUT preserves unrelated metadata.
    $results = @(
        foreach ($change in $changes) {
            $outcome = 'Unchanged'
            $errorMessage = ''
            if ($change.changed) {
                try {
                    Set-DeployRMetadata -Type $change.type -Object $change.object -ErrorAction Stop | Out-Null
                    $lookup = $change.lookup
                    $saved = Get-DeployRMetadata @lookup
                    if ($null -eq $saved -or
                        ($tagMode -ne 'None' -and (Get-ComparableTags $saved.tags) -cne (Get-ComparableTags $change.tags)) -or
                        ($change.checkStatus -and [string]$saved.status -cne $status)) { throw 'The server did not retain the requested metadata changes.' }
                    $outcome = 'Updated'
                    Write-Activity "Updated metadata: $($change.key)."
                }
                catch {
                    $outcome = 'Failed'
                    $errorMessage = $_.Exception.Message
                    if ((Get-HttpStatusCode $_.Exception) -eq 403) { $errorMessage = "Permission denied (403). Check content metadata edit permissions. $errorMessage" }
                    Write-Activity "ERROR updating $($change.key): $errorMessage"
                }
            }
            @{ key = $change.key; outcome = $outcome; error = $errorMessage }
        }
    )
    return @{
        results = $results
        updated = @($results | Where-Object outcome -eq 'Updated').Count
        failed = @($results | Where-Object outcome -eq 'Failed').Count
        unchanged = @($results | Where-Object outcome -eq 'Unchanged').Count
    }
}

function Update-MarketContent {
    param([object]$Item)
    Set-DeployRMetadata -Type ContentItem -Object $Item.expected -ErrorAction Stop | Out-Null
    foreach ($version in @($Item.expected.versions)) {
        $folder = Join-Path (Split-Path $Item.sourceFile) "$($Item.id)\$($version.versionNo)"
        $compressed = Join-Path $folder "$($Item.id).wim"
        if ($Item.expected.contentItemType -eq 'Folder' -and (Test-Path -LiteralPath $compressed -PathType Leaf)) {
            # The normal update helper captures a new WIM; preserve precompressed market exports.
            $files = @(Get-ChildItem -LiteralPath $folder -Recurse -File)
            Invoke-DeployRRestMethod -RelativeUri "/v1/ContentItem/$($Item.id)/Versions/$($version.versionNo)/Upload?precompressed=true" -Method POST -Form @{ files = $files } -ErrorAction Stop | Out-Null
        }
        else {
            Update-DeployRContentItemContent -ContentId $Item.id -ContentVersion $version.versionNo -SourceFolder $folder -ErrorAction Stop | Out-Null
        }
    }
}

# Keep module-scoped authentication alive between requests; the pipe carries secrets
# in memory only. Completion files contain status, never credentials or tokens.
if ($Action -eq 'Session') {
    $connection = @{}
    while ($null -ne ($line = [Console]::In.ReadLine())) {
        $command = $line | ConvertFrom-Json
        $operationDirectory = [string]$command.workDirectory
        $success = $false
        $errorMessage = $null
        $errorKind = $null
        try {
            if ($command.action -notin @('Refresh', 'SetupClient', 'ClientInfo', 'Connect', 'Inventory', 'EditInventory', 'EditContent', 'Preflight', 'Import')) { throw 'Invalid session operation.' }
            if ($command.resetConnection) { $connection.Clear() }
            & $PSCommandPath -Action $command.action -WorkDirectory $operationDirectory -Session $connection -ConnectionPasscode ([string]$command.passcode)
            $success = $true
        }
        catch {
            $errorMessage = $_.Exception.Message
            $errorKind = [string]$_.Exception.Data['MarketErrorKind']
            [Console]::Error.WriteLine($_.Exception.ToString())
        }
        finally {
            $command = $null
            $line = $null
        }
        $completion = Join-Path $operationDirectory 'completion.tmp'
        $connectionStatus = if ($connection.server) {
            @{ server = $connection.server; checkedAt = $connection.checkedAt }
        } else { $null }
        @{
            success = $success
            errorMessage = $errorMessage
            errorKind = $errorKind
            connection = $connectionStatus
        } | ConvertTo-Json | Set-Content -LiteralPath $completion -Encoding utf8
        Move-Item -LiteralPath $completion -Destination (Join-Path $operationDirectory 'completion.json') -Force
    }
    return
}

try {
    $request = Get-Content -LiteralPath (Join-Path $WorkDirectory 'request.json') -Raw | ConvertFrom-Json
    switch ($Action) {
        'Refresh' {
            Write-Activity 'Downloading market catalog.'
            $manifest = Invoke-RestMethod -Uri "$repoRoot/StepDefinitions.json" -Headers $headers -TimeoutSec 60
            if (-not $manifest.stepDefinitions -or @($manifest.stepDefinitions).Count -eq 0) {
                throw 'The step-definition catalog is empty or invalid.'
            }
            $manifest | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $resultPath -Encoding utf8
            Write-Activity "Found $(@($manifest.stepDefinitions).Count) step definitions."
        }
        'SetupClient' {
            $server = Get-ServerUrl ([string]$request.server)
            $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
            if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
                throw 'Client extraction requires an elevated app. Restart MarketApp as administrator.'
            }
            if ([System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne [System.Runtime.InteropServices.Architecture]::X64) {
                throw 'Automatic client setup currently supports x64 Windows only.'
            }
            $id = '00000000-0000-0000-0001-000000000001'
            $stagingRoot = Join-Path $WorkDirectory 'client-extracted'
            $wim = Join-Path $WorkDirectory 'client.wim'
            New-Item -ItemType Directory -Path $stagingRoot -ErrorAction Stop | Out-Null
            Write-Activity 'Downloading the DeployR client WIM. This may take several minutes.'
            Invoke-WebRequest -Uri "$server/Content/$id/1/$id.wim" -OutFile $wim -TimeoutSec 1800
            Write-Activity 'Extracting the client; no task sequence will be started.'
            Expand-WindowsImage -ImagePath $wim -Index 1 -ApplyPath $stagingRoot -ErrorAction Stop | Out-Null
            $module = Join-Path $stagingRoot 'PSModules\DeployR.Utility\DeployR.Utility.psd1'
            if (-not (Test-Path -LiteralPath $module -PathType Leaf)) { throw 'The extracted client does not contain DeployR.Utility.' }
            $clientInfo = Get-MarketClientInfo -ModulePath $module
            if (-not $clientInfo.clientVersion) { throw 'Cannot determine the downloaded client version. The staged files were retained in the operation folder.' }
            $clientsRoot = Join-Path ([string]$request.dataRoot) 'Clients'
            $clientRoot = Join-Path $clientsRoot $clientInfo.clientVersion
            New-Item -ItemType Directory -Path $clientsRoot -Force | Out-Null
            if (Test-Path -LiteralPath $clientRoot) {
                $existing = Get-MarketClientInfo -ModulePath (Join-Path $clientRoot 'PSModules\DeployR.Utility\DeployR.Utility.psd1')
                if ($existing.clientVersion -ne $clientInfo.clientVersion -or $existing.moduleVersion -ne $clientInfo.moduleVersion) {
                    throw "The existing client folder '$clientRoot' has different version information. It was not overwritten."
                }
                Write-Activity "Reusing existing client version $($clientInfo.clientVersion)."
                Remove-Item -LiteralPath $stagingRoot -Recurse -Force
            }
            else {
                Move-Item -LiteralPath $stagingRoot -Destination $clientRoot -ErrorAction Stop
            }
            $clientInfo = Get-MarketClientInfo -ModulePath (Join-Path $clientRoot 'PSModules\DeployR.Utility\DeployR.Utility.psd1')
            $tag = [ordered]@{
                server = $server
                downloadedAt = [DateTimeOffset]::UtcNow.ToString('o')
                modulePath = $clientInfo.modulePath
                moduleVersion = $clientInfo.moduleVersion
                clientVersion = $clientInfo.clientVersion
            }
            $tag | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $clientRoot 'market-client.json') -Encoding utf8
            Remove-Item -LiteralPath $wim -Force
            $tag | ConvertTo-Json | Set-Content -LiteralPath $resultPath -Encoding utf8
            Write-Activity "Client extracted to $clientRoot; client version: $($clientInfo.clientVersion); module version: $($clientInfo.moduleVersion)"
        }
        'ClientInfo' {
            Get-MarketClientInfo -ModulePath ([string]$request.modulePath) |
                ConvertTo-Json | Set-Content -LiteralPath $resultPath -Encoding utf8
            Write-Activity 'Read local DeployR client and module file versions.'
        }
        'Connect' {
            $server = Get-ServerUrl ([string]$request.server)
            $clientInfo = Get-MarketClientInfo -ModulePath ([string]$request.modulePath)
            if (-not $PSBoundParameters.ContainsKey('ConnectionPasscode')) { $passcode = [Console]::In.ReadLine() }
            Connect-MarketServer -Server $server -ModulePath $clientInfo.modulePath -Passcode $passcode
            $passcode = $null
            @{
                server = $server
                checkedAt = [DateTimeOffset]::UtcNow.ToString('o')
                moduleVersion = $clientInfo.moduleVersion
                clientVersion = $clientInfo.clientVersion
            } | ConvertTo-Json | Set-Content -LiteralPath $resultPath -Encoding utf8
            Write-Activity "Connection verified to $server."
        }
        'Inventory' {
            $server = Get-ServerUrl ([string]$request.server)
            if (-not $PSBoundParameters.ContainsKey('ConnectionPasscode')) { $passcode = [Console]::In.ReadLine() }
            $clientInfo = Get-MarketClientInfo -ModulePath ([string]$request.modulePath)
            Connect-MarketServer -Server $server -ModulePath $clientInfo.modulePath -Passcode $passcode
            $passcode = $null
            Write-Activity "Reading server inventory: $($request.section). No server changes will be made."
            Get-MarketInventory -Section ([string]$request.section) -ContentId ([string]$request.contentId) |
                ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $resultPath -Encoding utf8
            Write-Activity 'Server inventory refreshed.'
        }
        { $_ -in @('EditInventory', 'EditContent') } {
            $server = Get-ServerUrl ([string]$request.server)
            if (-not $PSBoundParameters.ContainsKey('ConnectionPasscode')) { $passcode = [Console]::In.ReadLine() }
            $clientInfo = Get-MarketClientInfo -ModulePath ([string]$request.modulePath)
            Connect-MarketServer -Server $server -ModulePath $clientInfo.modulePath -Passcode $passcode
            $passcode = $null
            $result = if ($Action -eq 'EditInventory') {
                @{ targets = @(Get-ContentEditTargets) }
            }
            else {
                Invoke-ContentMetadataEdit -Request $request
            }
            $result | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $resultPath -Encoding utf8
        }
        { $_ -in @('Preflight', 'Import') } {
            $server = Get-ServerUrl ([string]$request.server)
            if (-not $PSBoundParameters.ContainsKey('ConnectionPasscode')) { $passcode = [Console]::In.ReadLine() }
            $module = [string]$request.modulePath
            if (-not (Test-Path -LiteralPath $module -PathType Leaf) -and -not (Test-Path -LiteralPath $module -PathType Container)) {
                throw "DeployR.Utility was not found at '$module'. Set the module path or use Download client."
            }
            $clientInfo = Get-MarketClientInfo -ModulePath $module
            if ($request.planId) {
                $plan = $Session.importPlan
                if ($null -eq $plan -or $plan.planId -ne $request.planId -or $plan.server -ne $server -or $plan.modulePath -ne $clientInfo.modulePath) {
                    throw 'The import scan is no longer available for this connection. Scan the selection again.'
                }
                $downloadRoot = $plan.downloadRoot
            }
            else {
                $selectedIds = @($request.ids | ForEach-Object { [string]$_ })
                if ($selectedIds.Count -eq 0) { throw 'Select at least one step definition.' }
                $manifest = Get-Content -LiteralPath ([string]$request.manifestPath) -Raw | ConvertFrom-Json
                $definitions = @($manifest.stepDefinitions | Where-Object { [string]$_.id -in $selectedIds })
                if ($definitions.Count -ne $selectedIds.Count) { throw 'The selection does not match the saved catalog. Refresh and retry.' }
                $contentItems = @{}
                foreach ($definition in $definitions) {
                    $id = [guid]::Empty
                    if (-not [guid]::TryParse([string]$definition.id, [ref]$id)) { throw 'Invalid step-definition ID.' }
                    $stepPath = Get-SafePath ([string]$definition.jsonFile)
                    if (-not $stepPath.StartsWith('StepDefJSONs/', [StringComparison]::OrdinalIgnoreCase)) { throw 'Invalid step-definition path.' }
                    foreach ($reference in @($definition.referencedContentItems | Where-Object { $_ })) {
                        $contentId = [string]$reference.id
                        if (-not [guid]::TryParse($contentId, [ref]$id)) { throw 'Invalid content-item ID.' }
                        $folder = Get-SafePath ([string]$reference.contentFolder)
                        $metadata = Get-SafePath ([string]$reference.metadataFile)
                        $parts = $folder -split '/'
                        $metadataParts = $metadata -split '/'
                        if ($parts.Count -notin @(2, 3) -or $parts[0] -ne 'StepDefRefContent' -or $parts[-1] -ne $contentId -or
                            $metadataParts.Count -ne $parts.Count -or
                            ($metadataParts[0..($metadataParts.Count - 2)] -join '/') -ne ($parts[0..($parts.Count - 2)] -join '/') -or
                            -not $metadataParts[-1].EndsWith('.json', [StringComparison]::OrdinalIgnoreCase)) {
                            throw "Invalid content paths for '$contentId'."
                        }
                        if ($contentItems.ContainsKey($contentId) -and
                            ($contentItems[$contentId].contentFolder -ne $folder -or $contentItems[$contentId].metadataFile -ne $metadata)) {
                            throw "Conflicting content paths for '$contentId'."
                        }
                        $contentItems[$contentId] = $reference
                    }
                }
                $downloadRoot = Join-Path ([string]$request.downloadPath) ("MarketImport-{0}-{1}" -f (Get-Date -Format 'yyyyMMdd-HHmmss'), [guid]::NewGuid().ToString('N').Substring(0, 8))
                New-Item -ItemType Directory -Path $downloadRoot -ErrorAction Stop | Out-Null
                foreach ($definition in $definitions) {
                    $path = Save-MarketFile -RelativePath ([string]$definition.jsonFile) -Root $downloadRoot
                    $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                    if ([string]$json.id -ne [string]$definition.id) { throw "Step-definition ID mismatch in '$path'." }
                }
                foreach ($contentId in $contentItems.Keys) {
                    $reference = $contentItems[$contentId]
                    $path = Save-MarketFile -RelativePath ([string]$reference.metadataFile) -Root $downloadRoot
                    $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                    if ([string]$json.id -ne $contentId) { throw "Content-item ID mismatch in '$path'." }
                    $repoPath = "StepDefinitions/$($reference.contentFolder)"
                    Save-ContentDirectory -RepositoryPath $repoPath -ContentRoot $repoPath -DestinationRoot $downloadRoot
                }
            }
            Connect-MarketServer -Server $server -ModulePath $clientInfo.modulePath -Passcode $passcode
            $passcode = $null
            Write-Activity 'Scanning the server for matching GUIDs and names.'
            $inventory = @{
                StepDefinition = @($Session.stepDefinitions)
                ContentItem = @(Get-DeployRMetadata -Type ContentItem -ErrorAction Stop | Where-Object { $_ })
            }
            if (-not $request.planId) {
                $items = @(
                    foreach ($contentId in $contentItems.Keys) {
                        $path = Get-LocalPath $downloadRoot ([string]$contentItems[$contentId].metadataFile)
                        $expected = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                        New-ImportPlanItem -Type ContentItem -Expected $expected -SourceFile $path -Inventory $inventory.ContentItem
                    }
                    foreach ($definition in $definitions) {
                        $path = Get-LocalPath $downloadRoot ([string]$definition.jsonFile)
                        $expected = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                        $references = @($definition.referencedContentItems | Where-Object { $_ } | ForEach-Object { [string]$_.id })
                        New-ImportPlanItem -Type StepDefinition -Expected $expected -SourceFile $path -Inventory $inventory.StepDefinition -References $references
                    }
                )
                $plan = [pscustomobject]@{
                    planId = [guid]::NewGuid().ToString('N'); server = $server; modulePath = $clientInfo.modulePath
                    downloadRoot = $downloadRoot; items = $items
                }
            }
            else {
                # All conflict checks finish before any write, including changes while dialogs were open.
                foreach ($item in $plan.items) {
                    $current = New-ImportPlanItem -Type $item.type -Expected $item.expected -SourceFile $item.sourceFile -Inventory $inventory[$item.type] -References $item.references
                    if ($current.action -ne $item.action -or $current.existingName -cne $item.existingName -or
                        (@($current.nameMatches.id) -join ',') -ne (@($item.nameMatches.id) -join ',')) {
                        throw "The server matches for '$($item.name)' changed after scanning. Scan the selection again."
                    }
                }
            }
            if ($Action -eq 'Preflight') {
                $Session.importPlan = $plan
                @{
                    planId = $plan.planId; server = $server; checkedAt = $Session.checkedAt
                    items = @($plan.items | Select-Object key, type, id, name, action, exists, existingName, nameMatches, references)
                } | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $resultPath -Encoding utf8
                Write-Activity "Scan complete. $($plan.items.Count) item(s) checked; no server changes made."
                break
            }
            $decisions = @{}
            foreach ($decision in @($request.decisions | Where-Object { $_ })) {
                if ($decisions.ContainsKey([string]$decision.key) -or [string]$decision.key -notin @($plan.items.key)) { throw 'Invalid or duplicate import decision.' }
                $decisions[[string]$decision.key] = $decision
            }
            $actions = @{}
            foreach ($item in $plan.items) {
                $decision = $decisions[$item.key]
                if ($null -ne $decision -and $decision.action -eq 'Skip') {
                    $actions[$item.key] = 'Skip'
                    continue
                }
                if ($null -ne $decision -and $decision.action -ne $item.action) { throw "Invalid import action for '$($item.name)'." }
                if ($item.action -ne 'Reuse') {
                    if ($item.action -eq 'Update' -and $request.alwaysOverwrite -ne $true -and $null -eq $decision) {
                        throw "Overwrite approval is required for '$($item.name)' ($($item.id))."
                    }
                    if ($item.nameMatches.Count -gt 0 -and
                        ($null -eq $decision -or (@($decision.approvedNameIds | Sort-Object) -join ',') -ne (@($item.nameMatches.id | Sort-Object) -join ','))) {
                        throw "Separate confirmation is required for the name-only conflict '$($item.name)'."
                    }
                }
                $actions[$item.key] = $item.action
            }
            $activeSteps = @($plan.items | Where-Object { $_.type -eq 'StepDefinition' -and $actions[$_.key] -ne 'Skip' })
            foreach ($item in $activeSteps) {
                if (@($item.references | Where-Object { $actions["ContentItem/$_"] -eq 'Skip' }).Count -gt 0) {
                    $actions[$item.key] = 'Skip'
                    Write-Activity "Skipping step definition $($item.name) because a required content item was skipped."
                }
            }
            $activeSteps = @($activeSteps | Where-Object { $actions[$_.key] -ne 'Skip' })
            $requiredContent = @($activeSteps.references | Sort-Object -Unique)
            $null = $Session.Remove('importPlan')
            $counts = @{ Create = 0; Update = 0; Reuse = 0; Skip = 0 }
            foreach ($item in $plan.items) {
                $itemAction = $actions[$item.key]
                if ($item.type -eq 'ContentItem' -and $item.id -notin $requiredContent) { $itemAction = 'Skip' }
                $counts[$itemAction]++
                if ($itemAction -eq 'Skip') {
                    Write-Activity "Skipping $($item.type) $($item.name) ($($item.id))."
                    continue
                }
                if ($itemAction -eq 'Reuse') {
                    Write-Activity "Reusing unchanged content item $($item.name); configuration and version hashes match (local labels and notes preserved)."
                    continue
                }
                $importContext = "importing $($item.type) '$($item.name)'"
                $verb = if ($itemAction -eq 'Create') { 'Creating' } else { 'Updating' }
                Write-Activity "$verb $($item.type) $($item.name) ($($item.id))."
                if ($itemAction -eq 'Update') {
                    if ($item.type -eq 'ContentItem') { Update-MarketContent -Item $item }
                    else { Set-DeployRMetadata -Type StepDefinition -Object $item.expected -ErrorAction Stop | Out-Null }
                }
                elseif ($item.type -eq 'ContentItem') { Import-DeployRContentItem -SourceFile $item.sourceFile -ErrorAction Stop | Out-Null }
                else { Import-DeployRStepDefinition -SourceFile $item.sourceFile -ErrorAction Stop | Out-Null }
            }
            @{ downloadRoot = $downloadRoot; server = $server; checkedAt = [DateTimeOffset]::UtcNow.ToString('o'); counts = $counts } | ConvertTo-Json | Set-Content -LiteralPath $resultPath -Encoding utf8
            Write-Activity "Import complete. Created: $($counts.Create), updated: $($counts.Update), reused: $($counts.Reuse), skipped: $($counts.Skip). Downloads: $downloadRoot"
        }
    }
}
catch {
    $failure = $_.Exception
    if ($importContext -and (Get-HttpStatusCode -Exception $failure) -eq 403) {
        $message = "DeployR returned HTTP 403 (Forbidden) while $importContext. The connection and read check succeeded, but the server refused this write. Check that the signed-in account has DeployR permission to create or update content items and step definitions. Changing accounts requires a new connection. Downloads are retained at '$downloadRoot'."
        $failure = [UnauthorizedAccessException]::new($message, $failure)
        $failure.Data['MarketErrorKind'] = 'ImportForbidden'
    }
    Write-Activity "ERROR: $($failure.Message)"
    if ($persistent) { throw $failure }
    [Console]::Error.WriteLine($failure.ToString())
    exit 1
}
