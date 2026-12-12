#Requires -Version 7.0

<#
.SYNOPSIS
    Tests market downloads and import ordering without a DeployR server.
.DESCRIPTION
    Uses temporary fixture files, mocked GitHub responses, and a mock DeployR
    module. Also checks that a path traversal is rejected before downloading.
.EXAMPLE
    pwsh -NoProfile -File .\Tests\MarketWorker.Tests.ps1
.NOTES
    Author: Copilot
    Created: 2026-12-10
    Change History:
    2026-12-10 - Initial worker integration tests.
    2026-12-10 - Test connection verification and version-named client setup.
    2026-12-11 - Verify authenticated state survives between worker requests.
    2026-12-11 - Verify forbidden writes retain the connection and report permission guidance.
    2026-12-11 - Test reuse of unchanged referenced content and updates of changed dependencies.
    2026-12-11 - Test conflict approvals, direct updates, dependency skips, and stale scans.
    2026-12-11 - Verify read-only server inventory and x64 boot-image reference resolution.
    2026-12-11 - Verify full content-item details include item tags and separate version tags.
    2026-12-11 - Test guarded metadata edits, tag modes, activation, stale selections, and partial permission failures.
#>

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$worker = Join-Path (Split-Path $PSScriptRoot) 'MarketWorker.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) "DeployRMarketTests-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $root -ErrorAction Stop | Out-Null
$originalInput = [Console]::In
$originalLog = $env:MARKET_TEST_LOG
$originalDenyRead = $env:MARKET_TEST_DENY_READ
$global:MarketTestFixtures = Join-Path $root 'fixtures'
$env:MARKET_TEST_LOG = Join-Path $root 'calls.log'
$contentId = 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab'
$stepIds = @('753771ea-0a3b-4e34-9931-301e0971c3c3', 'f773b057-22c4-4a8e-bbcc-a98919189b9e')
$sessionProcess = $null

function global:Invoke-WebRequest {
    param($Uri, $Headers, $OutFile, $TimeoutSec)
    if ([string]$Uri -eq 'https://example.test:7281/Content/00000000-0000-0000-0001-000000000001/1/00000000-0000-0000-0001-000000000001.wim') {
        'fixture WIM' | Set-Content -LiteralPath $OutFile
        return
    }
    $prefix = 'https://raw.githubusercontent.com/gwblok/DeployRMarket/main/StepDefinitions/'
    if (-not ([string]$Uri).StartsWith($prefix, [StringComparison]::Ordinal)) { throw "Unexpected URL: $Uri" }
    $relative = [uri]::UnescapeDataString(([string]$Uri).Substring($prefix.Length)).Replace('/', '\')
    Copy-Item -LiteralPath (Join-Path $global:MarketTestFixtures $relative) -Destination $OutFile
}

function global:Expand-WindowsImage {
    param($ImagePath, $Index, $ApplyPath, $ErrorAction)
    Copy-Item -Path (Join-Path $global:MarketTestFixtures 'client\*') -Destination $ApplyPath -Recurse
}

function global:Invoke-RestMethod {
    param($Uri, $Headers, $TimeoutSec)
    $path = [uri]::UnescapeDataString(([uri]$Uri).AbsolutePath)
    $prefix = '/repos/gwblok/DeployRMarket/contents/StepDefinitions/StepDefRefContent/Shared'
    if ($path -eq "$prefix/d819ff51-72a1-4e3c-bdf3-fcb69cf1bbab") {
        return [pscustomobject]@{ type = 'dir'; path = 'StepDefinitions/StepDefRefContent/Shared/d819ff51-72a1-4e3c-bdf3-fcb69cf1bbab/1' }
    }
    if ($path -eq "$prefix/d819ff51-72a1-4e3c-bdf3-fcb69cf1bbab/1") {
        return [pscustomobject]@{ type = 'file'; path = 'StepDefinitions/StepDefRefContent/Shared/d819ff51-72a1-4e3c-bdf3-fcb69cf1bbab/1/d819ff51-72a1-4e3c-bdf3-fcb69cf1bbab.wim' }
    }
    throw "Unexpected API path: $path"
}

try {
    # Create an isolated catalog with two steps sharing a single content item.
    $contentFolder = "StepDefRefContent/Shared/$contentId"
    $metadataFile = "StepDefRefContent/Shared/$contentId.json"
    $reference = @{ id = $contentId; name = 'Shared'; contentFolder = $contentFolder; metadataFile = $metadataFile }
    $definitions = @(
        @{ id = $stepIds[0]; name = 'First'; jsonFile = 'StepDefJSONs/first.json'; referencedContentItems = @($reference) }
        @{ id = $stepIds[1]; name = 'Second'; jsonFile = 'StepDefJSONs/second.json'; referencedContentItems = @($reference) }
    )
    $manifestPath = Join-Path $root 'manifest.json'
    @{ stepDefinitions = $definitions } | ConvertTo-Json -Depth 10 | Set-Content $manifestPath
    foreach ($directory in @('StepDefJSONs', 'StepDefRefContent\Shared', "StepDefRefContent\Shared\$contentId\1")) {
        New-Item -ItemType Directory -Path (Join-Path $global:MarketTestFixtures $directory) -Force | Out-Null
    }
    @{ id = $stepIds[0]; name = 'First' } | ConvertTo-Json | Set-Content (Join-Path $global:MarketTestFixtures 'StepDefJSONs\first.json')
    @{ id = $stepIds[1]; name = 'Second' } | ConvertTo-Json | Set-Content (Join-Path $global:MarketTestFixtures 'StepDefJSONs\second.json')
    $contentMetadata = @{
        id = $contentId; name = 'Shared'; description = 'Market source'; tags = @('market')
        contentItemType = 'Folder'; contentItemPurpose = 'Other'
        versions = @(@{
            id = 'e754f30d-cf06-4b19-b487-e704bd5edb0b'; versionNo = 1; hash = 'fixture-content-hash'
            contentSize = 15; status = 'Active'; description = 'Market version notes'
            installationCommandLine = $null; createdDate = 1; lastModifiedDate = 2
        })
    }
    $contentMetadata | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $global:MarketTestFixtures "StepDefRefContent\Shared\$contentId.json")
    'fixture content' | Set-Content (Join-Path $global:MarketTestFixtures "StepDefRefContent\Shared\$contentId\1\$contentId.wim")
    $module = Join-Path $root 'MockDeployR.psm1'
    @'
$script:authenticated = $false
function Connect-DeployR {
    [CmdletBinding()] param([string]$Url, [string]$Passcode)
    if ($Url -ne 'https://example.test:7281' -or $Passcode -ne 'test-passcode') { throw 'Incorrect connection parameters.' }
    Add-Content $env:MARKET_TEST_LOG 'connect'
    $script:authenticated = $true
}
function Get-DeployRMetadata {
    [CmdletBinding()] param([string]$Type, [string]$Id, [int]$Version)
    if (-not $script:authenticated) { throw 'Authentication state was lost.' }
    if ((Test-Path -LiteralPath "$env:MARKET_TEST_LOG.editor-item") -and $Type -in @('ContentItem', 'ContentItemVersion')) {
        if ($Type -eq 'ContentItemVersion') {
            return (Get-Content -LiteralPath "$env:MARKET_TEST_LOG.editor-v$Version" -Raw | ConvertFrom-Json)
        }
        $item = Get-Content -LiteralPath "$env:MARKET_TEST_LOG.editor-item" -Raw | ConvertFrom-Json
        $item | Add-Member -NotePropertyName versions -NotePropertyValue @(
            Get-Content -LiteralPath "$env:MARKET_TEST_LOG.editor-v1" -Raw | ConvertFrom-Json
            Get-Content -LiteralPath "$env:MARKET_TEST_LOG.editor-v2" -Raw | ConvertFrom-Json
        ) -Force
        return $item
    }
    if ($Type -eq 'BootImage') {
        return (Get-Content -LiteralPath "$env:MARKET_TEST_LOG.boot" -Raw | ConvertFrom-Json)
    }
    if ($Type -eq 'ContentItem') {
        if (Test-Path -LiteralPath "$env:MARKET_TEST_LOG.scan-error") { throw 'Fixture inventory read failed.' }
        if ($Id -and $Id -ne 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab') { throw 'Incorrect content lookup.' }
        if (Test-Path -LiteralPath "$env:MARKET_TEST_LOG.existing") {
            if (-not $Id -and (Test-Path -LiteralPath "$env:MARKET_TEST_LOG.summary")) {
                return (Get-Content -LiteralPath "$env:MARKET_TEST_LOG.existing" -Raw | ConvertFrom-Json |
                    Select-Object id, name, contentItemType, contentItemPurpose)
            }
            return (Get-Content -LiteralPath "$env:MARKET_TEST_LOG.existing" -Raw | ConvertFrom-Json)
        }
        if (-not $Id) { return }
        throw [Net.Http.HttpRequestException]::new('Fixture content not found.', $null, [Net.HttpStatusCode]::NotFound)
    }
    if ($Type -ne 'StepDefinition') { throw 'Incorrect metadata type.' }
    if ($env:MARKET_TEST_DENY_READ -eq 'true' -or (Test-Path -LiteralPath "$env:MARKET_TEST_LOG.expired")) { throw 'Read access denied by fixture.' }
    Add-Content $env:MARKET_TEST_LOG 'read'
    if (Test-Path -LiteralPath "$env:MARKET_TEST_LOG.steps") {
        return (Get-Content -LiteralPath "$env:MARKET_TEST_LOG.steps" -Raw | ConvertFrom-Json)
    }
}
function Import-DeployRContentItem {
    [CmdletBinding()] param([string]$SourceFile, [switch]$Force)
    if ($Force -or -not (Test-Path -LiteralPath $SourceFile)) { throw 'New content must be created without forced fallback.' }
    if (-not $script:authenticated) { throw 'Content import lost authentication.' }
    if (Test-Path -LiteralPath "$env:MARKET_TEST_LOG.forbidden") {
        throw 'Request failed after 1 attempt(s): Response status code does not indicate success: 403 (Forbidden).'
    }
    Add-Content $env:MARKET_TEST_LOG 'content'
}
function Import-DeployRStepDefinition {
    [CmdletBinding()] param([string]$SourceFile, [switch]$Force)
    if ($Force -or -not (Test-Path -LiteralPath $SourceFile)) { throw 'New steps must be created without forced fallback.' }
    if (-not $script:authenticated) { throw 'Step import lost authentication.' }
    Add-Content $env:MARKET_TEST_LOG 'step'
}
function Set-DeployRMetadata {
    [CmdletBinding()] param([string]$Type, [object]$Object)
    if (-not $script:authenticated -or -not $Object.id) { throw 'Invalid metadata update.' }
    if (Test-Path -LiteralPath "$env:MARKET_TEST_LOG.editor-item") {
        if ($Type -eq 'ContentItemVersion' -and $Object.versionNo -eq 2 -and (Test-Path -LiteralPath "$env:MARKET_TEST_LOG.editor-deny")) {
            throw [Net.Http.HttpRequestException]::new('Fixture metadata write forbidden.', $null, [Net.HttpStatusCode]::Forbidden)
        }
        $suffix = if ($Type -eq 'ContentItemVersion') { "v$($Object.versionNo)" } else { 'item' }
        $Object | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath "$env:MARKET_TEST_LOG.editor-$suffix"
        Add-Content $env:MARKET_TEST_LOG "edit:$suffix"
        return
    }
    $call = if ($Type -eq 'StepDefinition') { 'step-update' } else { 'content-update' }
    Add-Content $env:MARKET_TEST_LOG $call
}
function Invoke-DeployRRestMethod {
    [CmdletBinding()] param([string]$RelativeUri, [string]$Method, [hashtable]$Form)
    if (-not $script:authenticated -or $Method -ne 'POST' -or
        $RelativeUri -ne '/v1/ContentItem/d819ff51-72a1-4e3c-bdf3-fcb69cf1bbab/Versions/1/Upload?precompressed=true' -or
        $Form.files.Count -ne 1 -or $Form.files[0].Name -ne 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab.wim') {
        throw 'Invalid precompressed content upload.'
    }
    Add-Content $env:MARKET_TEST_LOG 'upload'
}
'@ | Set-Content $module
    $run = Join-Path $root 'run'
    New-Item -ItemType Directory -Path $run | Out-Null
    $request = @{
        server = 'https://example.test:7281'; modulePath = $module
        downloadPath = (Join-Path $root 'downloads'); manifestPath = $manifestPath; ids = $stepIds
    }
    $request | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $run 'request.json')
    [Console]::SetIn([IO.StringReader]::new("test-passcode`n"))
    & $worker -Action Import -WorkDirectory $run
    if ((@(Get-Content $env:MARKET_TEST_LOG) -join ',') -ne 'connect,read,content,step,step') {
        throw 'Content should be imported once, before both step definitions.'
    }
    $result = Get-Content (Join-Path $run 'result.json') -Raw | ConvertFrom-Json
    if (-not (Test-Path -LiteralPath (Join-Path $result.downloadRoot "$contentFolder\1\$contentId.wim"))) {
        throw 'Referenced content was not downloaded.'
    }
    Write-Host 'PASS: shared content download and import ordering'

    foreach ($scenario in @('Matching', 'ChangedHash', 'ChangedConfiguration', 'MissingHash')) {
        $existing = $contentMetadata | ConvertTo-Json -Depth 10 | ConvertFrom-Json
        $existing.name = 'Local friendly name'
        $existing.description = 'Local source'
        $existing.tags = $null
        $existing.versions[0].description = 'Local version notes'
        $existing.versions[0].createdDate = 10
        $existing.versions[0].lastModifiedDate = 20
        switch ($scenario) {
            'ChangedHash' { $existing.versions[0].hash = 'different-hash' }
            'ChangedConfiguration' { $existing.versions[0].installationCommandLine = 'different-command' }
            'MissingHash' { $existing.versions[0].hash = $null }
        }
        $existing | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath "$env:MARKET_TEST_LOG.existing"
        $comparisonRun = Join-Path $root "content-$scenario"
        New-Item -ItemType Directory -Path $comparisonRun | Out-Null
        $comparisonRequest = $request.Clone()
        $comparisonRequest.alwaysOverwrite = $true
        $comparisonRequest | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $comparisonRun 'request.json')
        $callsBeforeComparison = @(Get-Content -LiteralPath $env:MARKET_TEST_LOG).Count
        & $worker -Action Import -WorkDirectory $comparisonRun -Session @{} -ConnectionPasscode 'test-passcode'
        $calls = @(Get-Content -LiteralPath $env:MARKET_TEST_LOG | Select-Object -Skip $callsBeforeComparison)
        $expectedCalls = if ($scenario -eq 'Matching') { 'connect,read,step,step' } else { 'connect,read,content-update,upload,step,step' }
        if (($calls -join ',') -ne $expectedCalls) { throw "Incorrect dependency behavior for $scenario`: $($calls -join ',')" }
        if ($scenario -eq 'Matching' -and (Get-Content (Join-Path $comparisonRun 'activity.log') -Raw) -notlike '*Reusing unchanged content item*') {
            throw 'Dependency reuse was not reported.'
        }
        Remove-Item -LiteralPath "$env:MARKET_TEST_LOG.existing"
    }
    Write-Host 'PASS: matching content is reused despite local notes; changed hashes/configuration and unknown hashes are not skipped'

    function Invoke-FixtureOperation {
        param([string]$Name, [string]$Action, [hashtable]$Request, [hashtable]$Session)
        $directory = Join-Path $root $Name
        New-Item -ItemType Directory -Path $directory -ErrorAction Stop | Out-Null
        $Request | ConvertTo-Json -Depth 20 | Set-Content (Join-Path $directory 'request.json')
        & $worker -Action $Action -WorkDirectory $directory -Session $Session -ConnectionPasscode 'test-passcode'
        return (Get-Content (Join-Path $directory 'result.json') -Raw | ConvertFrom-Json)
    }

    function Assert-NoFixtureWrites {
        param([int]$Since)
        if (@(Get-Content $env:MARKET_TEST_LOG | Select-Object -Skip $Since |
            Where-Object { $_ -in @('content', 'step', 'content-update', 'step-update', 'upload') -or $_ -like 'edit:*' }).Count -gt 0) {
            throw 'The worker wrote to the server before all approvals and checks were complete.'
        }
    }

    # Inventory must reuse authentication, exclude built-ins, and never write metadata.
    $inventorySession = @{}
    @(
        @{ id = $stepIds[0]; name = 'Custom step'; readOnly = $false; typeName = 'Script' }
        @{ id = $stepIds[1]; name = 'Built-in step'; readOnly = $true }
    ) | ConvertTo-Json | Set-Content "$env:MARKET_TEST_LOG.steps"
    $contentMetadata | ConvertTo-Json -Depth 10 | Set-Content "$env:MARKET_TEST_LOG.existing"
    @(
        @{
            id = '00000003-0000-0000-0000-000000000001'; name = 'Windows PE x64'
            architecture = 'X64'; platform = 'Windows'; status = 'Generated'
            relativePath = 'Content/Boot/winpe_amd64.wim'; lastGenerationStatus = 'Generated'
            driversContentItem = "${contentId}:1"
            extraFilesContentItem = '11111111-2222-3333-4444-555555555555:2'
        }
        @{ id = 'other-image'; name = 'ARM image'; architecture = 'arm64'; platform = 'Windows' }
    ) | ConvertTo-Json -Depth 10 | Set-Content "$env:MARKET_TEST_LOG.boot"
    $beforeInventory = @(Get-Content $env:MARKET_TEST_LOG).Count
    $inventoryRequest = @{ server = $request.server; modulePath = $module; section = 'steps' }
    $inventory = Invoke-FixtureOperation -Name 'inventory-steps' -Action Inventory -Request $inventoryRequest -Session $inventorySession
    if ($inventory.items.Count -ne 1 -or $inventory.items[0].name -ne 'Custom step') { throw 'Inventory did not exclude built-in steps.' }
    $inventoryRequest.section = 'content'
    $inventory = Invoke-FixtureOperation -Name 'inventory-content' -Action Inventory -Request $inventoryRequest -Session $inventorySession
    if ($inventory.items.Count -ne 1 -or $inventory.items[0].id -ne $contentId) { throw 'Content inventory was not returned.' }
    $taggedContent = $contentMetadata | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    $taggedContent.tags = @('item-tag', 'shared')
    $taggedContent.versions[0] | Add-Member -NotePropertyName tags -NotePropertyValue @('version-tag', 'stable')
    $taggedContent.versions += [pscustomobject]@{ versionNo = 2; status = 'Draft'; tags = @() }
    $taggedContent | ConvertTo-Json -Depth 10 | Set-Content "$env:MARKET_TEST_LOG.existing"
    'summary only' | Set-Content "$env:MARKET_TEST_LOG.summary"
    $inventoryRequest.contentId = $contentId
    $inventory = Invoke-FixtureOperation -Name 'inventory-content-tags' -Action Inventory -Request $inventoryRequest -Session $inventorySession
    $detail = $inventory.items[0].details
    $firstVersion = $inventory.items[0].versions | Where-Object versionNo -eq 1
    $secondVersion = $inventory.items[0].versions | Where-Object versionNo -eq 2
    if ($detail -notlike '*Content item tags: item-tag, shared*' -or
        $firstVersion.status -ne 'Active' -or ($firstVersion.tags -join ',') -ne 'version-tag,stable' -or
        $secondVersion.status -ne 'Draft' -or $secondVersion.tags.Count -ne 0) { throw 'Full content-item tags and individual version tags were not shown.' }
    $taggedContent.tags = $null
    $taggedContent | ConvertTo-Json -Depth 10 | Set-Content "$env:MARKET_TEST_LOG.existing"
    $inventory = Invoke-FixtureOperation -Name 'inventory-content-no-tags' -Action Inventory -Request $inventoryRequest -Session $inventorySession
    if ($inventory.items[0].details -notlike '*Content item tags: None*') { throw 'Untagged content items were not identified.' }
    $inventoryRequest.Remove('contentId')
    Remove-Item -LiteralPath "$env:MARKET_TEST_LOG.summary"
    $inventoryRequest.section = 'boot'
    $inventory = Invoke-FixtureOperation -Name 'inventory-boot' -Action Inventory -Request $inventoryRequest -Session $inventorySession
    if ($inventory.items.Count -ne 1 -or $inventory.items[0].references.Count -ne 5) { throw 'Boot inventory did not return one Windows x64 image and its five reference slots.' }
    $driverReference = $inventory.items[0].references | Where-Object label -eq 'Drivers'
    $certificateReference = $inventory.items[0].references | Where-Object label -eq 'Certificate'
    $extraReference = $inventory.items[0].references | Where-Object label -eq 'Extra files'
    if ($driverReference.name -ne 'Shared' -or $driverReference.version -ne '1' -or
        $certificateReference.name -ne 'Not set' -or $extraReference.name -notlike 'Unavailable content item*') {
        throw 'Boot references did not distinguish assigned, unassigned, and unavailable content.'
    }
    $inventoryCalls = @(Get-Content $env:MARKET_TEST_LOG | Select-Object -Skip $beforeInventory)
    if (@($inventoryCalls | Where-Object { $_ -eq 'connect' }).Count -ne 1) { throw 'Inventory did not reuse the authenticated session.' }
    Assert-NoFixtureWrites -Since $beforeInventory
    '[]' | Set-Content "$env:MARKET_TEST_LOG.boot"
    $inventory = Invoke-FixtureOperation -Name 'inventory-no-boot' -Action Inventory -Request $inventoryRequest -Session $inventorySession
    if ($inventory.items.Count -ne 0) { throw 'Missing x64 images did not return an empty list.' }
    $inventoryRequest.section = 'content'
    'fixture read failure' | Set-Content "$env:MARKET_TEST_LOG.scan-error"
    $failedRead = $false
    try { $null = Invoke-FixtureOperation -Name 'inventory-failed' -Action Inventory -Request $inventoryRequest -Session $inventorySession }
    catch {
        if ($_.Exception.Message -notlike '*Fixture inventory read failed*') { throw }
        $failedRead = $true
    }
    if (-not $failedRead) { throw 'A failed inventory read was reported as success.' }
    Remove-Item -LiteralPath "$env:MARKET_TEST_LOG.scan-error"
    Assert-NoFixtureWrites -Since $beforeInventory
    Remove-Item -LiteralPath "$env:MARKET_TEST_LOG.existing", "$env:MARKET_TEST_LOG.boot"
    Write-Host 'PASS: read-only custom steps/content/boot inventory, named versioned references, empty images, and session reuse'

    $editorItem = @{ id = $contentId; name = 'Shared'; tags = @('keep'); description = 'Preserve item notes' }
    $editorItem | ConvertTo-Json | Set-Content "$env:MARKET_TEST_LOG.editor-item"
    foreach ($number in 1, 2) {
        @{
            id = [guid]::NewGuid().ToString(); contentItemId = $contentId; versionNo = $number
            status = 'In_Development'; tags = @('keep'); hash = 'preserve-hash'; installationCommandLine = 'preserve.exe'
        } | ConvertTo-Json | Set-Content "$env:MARKET_TEST_LOG.editor-v$number"
    }
    $editSession = @{}
    $editBase = @{ server = $request.server; modulePath = $module }
    $beforeEdits = @(Get-Content $env:MARKET_TEST_LOG).Count
    $editable = Invoke-FixtureOperation -Name 'editable-inventory' -Action EditInventory -Request $editBase -Session $editSession
    if ($editable.targets.Count -ne 3) { throw 'The editor must expose item tags and both explicit version rows.' }
    Assert-NoFixtureWrites -Since $beforeEdits
    $editRequest = $editBase.Clone()
    $editRequest.confirmed = $true
    $editRequest.status = 'Active'
    $editRequest.tagMode = 'Add'
    $editRequest.tags = @('new')
    $editRequest.targets = @($editable.targets | Where-Object { $null -eq $_.versionNo -or $_.versionNo -eq 1 })
    $edited = Invoke-FixtureOperation -Name 'edit-item-and-v1' -Action EditContent -Request $editRequest -Session $editSession
    $savedItem = Get-Content "$env:MARKET_TEST_LOG.editor-item" -Raw | ConvertFrom-Json
    $savedV1 = Get-Content "$env:MARKET_TEST_LOG.editor-v1" -Raw | ConvertFrom-Json
    $savedV2 = Get-Content "$env:MARKET_TEST_LOG.editor-v2" -Raw | ConvertFrom-Json
    if ($edited.updated -ne 2 -or $savedV1.status -ne 'Active' -or
        ($savedItem.tags -join ',') -ne 'keep,new' -or ($savedV1.tags -join ',') -ne 'keep,new' -or
        $savedV2.status -ne 'In_Development' -or ($savedV2.tags -join ',') -ne 'keep' -or
        $savedV1.hash -ne 'preserve-hash' -or $savedV1.installationCommandLine -ne 'preserve.exe' -or
        $savedItem.description -ne 'Preserve item notes') { throw 'Metadata edits changed unselected versions or unrelated fields.' }
    if ($savedItem.PSObject.Properties['versions']) { throw 'Item-tag updates must not send nested version metadata.' }
    $noopRequest = $editRequest.Clone()
    $noopRequest.targets = @(@{ contentId = $contentId; versionNo = 1; status = $savedV1.status; tags = @($savedV1.tags) })
    $beforeNoop = @(Get-Content $env:MARKET_TEST_LOG).Count
    $noop = Invoke-FixtureOperation -Name 'edit-noop' -Action EditContent -Request $noopRequest -Session $editSession
    if ($noop.unchanged -ne 1 -or $noop.updated -ne 0) { throw 'An already-current target was unnecessarily updated.' }
    Assert-NoFixtureWrites -Since $beforeNoop
    ($editRequest.targets | Where-Object { $null -eq $_.versionNo }).tags = @($savedItem.tags)
    $editRequest.tags = @('would-change-first-target')
    $beforeStale = @(Get-Content $env:MARKET_TEST_LOG).Count
    $staleRejected = $false
    try { $null = Invoke-FixtureOperation -Name 'edit-stale' -Action EditContent -Request $editRequest -Session $editSession }
    catch {
        if ($_.Exception.Message -notlike '*changed since it was loaded*') { throw }
        $staleRejected = $true
    }
    if (-not $staleRejected) { throw 'A stale metadata edit was accepted.' }
    Assert-NoFixtureWrites -Since $beforeStale
    foreach ($mode in @('Remove', 'Replace', 'Clear')) {
        $editable = Invoke-FixtureOperation -Name "editable-$mode" -Action EditInventory -Request $editBase -Session $editSession
        $editRequest.targets = @($editable.targets | Where-Object { $_.versionNo -eq 1 })
        $editRequest.status = ''
        $editRequest.tagMode = $mode
        $editRequest.tags = @('new')
        $edited = Invoke-FixtureOperation -Name "edit-$mode" -Action EditContent -Request $editRequest -Session $editSession
        $savedV1 = Get-Content "$env:MARKET_TEST_LOG.editor-v1" -Raw | ConvertFrom-Json
        $expectedTags = switch ($mode) { 'Remove' { 'keep' } 'Replace' { 'new' } 'Clear' { '' } }
        if (($savedV1.tags -join ',') -ne $expectedTags -or $savedV1.status -ne 'Active') { throw "Incorrect $mode tag edit." }
    }
    $editable = Invoke-FixtureOperation -Name 'editable-partial' -Action EditInventory -Request $editBase -Session $editSession
    $editRequest.targets = @($editable.targets | Where-Object { $null -ne $_.versionNo })
    $editRequest.tagMode = 'Add'
    $editRequest.tags = @('partial')
    'deny' | Set-Content "$env:MARKET_TEST_LOG.editor-deny"
    $edited = Invoke-FixtureOperation -Name 'edit-partial' -Action EditContent -Request $editRequest -Session $editSession
    if ($edited.updated -ne 1 -or $edited.failed -ne 1 -or
        @($edited.results | Where-Object { $_.outcome -eq 'Failed' -and $_.error -like '*Permission denied (403)*' }).Count -ne 1) {
        throw 'Partial permission failure was not reported accurately.'
    }
    $editRequest.confirmed = $false
    $beforeUnconfirmed = @(Get-Content $env:MARKET_TEST_LOG).Count
    $unconfirmedRejected = $false
    try { $null = Invoke-FixtureOperation -Name 'edit-unconfirmed' -Action EditContent -Request $editRequest -Session $editSession }
    catch {
        if ($_.Exception.Message -notlike '*Confirm the metadata changes*') { throw }
        $unconfirmedRejected = $true
    }
    if (-not $unconfirmedRejected) { throw 'Unconfirmed metadata edits were accepted.' }
    Assert-NoFixtureWrites -Since $beforeUnconfirmed
    Remove-Item -LiteralPath "$env:MARKET_TEST_LOG.editor-item", "$env:MARKET_TEST_LOG.editor-v1", "$env:MARKET_TEST_LOG.editor-v2", "$env:MARKET_TEST_LOG.editor-deny"
    Write-Host 'PASS: explicit activation/tag edits, field preservation, add/remove/replace/clear, stale and unconfirmed rejection, partial 403 reporting'

    # Keep one authenticated session across scan and apply, exactly as the window does.
    @{ id = $stepIds[0]; name = 'First' } | ConvertTo-Json | Set-Content "$env:MARKET_TEST_LOG.steps"
    $policySession = @{}
    $before = @(Get-Content $env:MARKET_TEST_LOG).Count
    $scan = Invoke-FixtureOperation -Name 'scan-guid' -Action Preflight -Request $request -Session $policySession
    Assert-NoFixtureWrites -Since $before
    if (@($scan.items | Where-Object { $_.id -eq $stepIds[0] -and $_.action -eq 'Update' }).Count -ne 1) {
        throw 'The scan did not identify an existing step GUID.'
    }
    $applyRequest = @{ server = $request.server; modulePath = $module; planId = $scan.planId }
    $caught = $false
    try { Invoke-FixtureOperation -Name 'missing-approval' -Action Import -Request $applyRequest -Session $policySession | Out-Null }
    catch {
        if ($_.Exception.Message -notlike '*Overwrite approval is required*') { throw }
        $caught = $true
    }
    if (-not $caught) { throw 'An existing GUID was overwritten without approval.' }
    Assert-NoFixtureWrites -Since $before
    $applyRequest.decisions = @(@{ key = "StepDefinition/$($stepIds[0])"; action = 'Update'; approvedNameIds = @() })
    $before = @(Get-Content $env:MARKET_TEST_LOG).Count
    $applied = Invoke-FixtureOperation -Name 'approved-guid' -Action Import -Request $applyRequest -Session $policySession
    $calls = @(Get-Content $env:MARKET_TEST_LOG | Select-Object -Skip $before)
    if (($calls -join ',') -ne 'read,content,step-update,step' -or $applied.counts.Update -ne 1) { throw 'An approved existing step must update directly, never try to create first.' }
    Write-Host 'PASS: read-only scan, mandatory GUID approval, direct updates, and shared authentication across scan/apply'

    $oneStepRequest = $request.Clone()
    $oneStepRequest.ids = @($stepIds[0])
    $scan = Invoke-FixtureOperation -Name 'scan-skip-guid' -Action Preflight -Request $oneStepRequest -Session $policySession
    $applyRequest.planId = $scan.planId
    $applyRequest.decisions = @(@{ key = "StepDefinition/$($stepIds[0])"; action = 'Skip' })
    $before = @(Get-Content $env:MARKET_TEST_LOG).Count
    $skipped = Invoke-FixtureOperation -Name 'skip-guid' -Action Import -Request $applyRequest -Session $policySession
    Assert-NoFixtureWrites -Since $before
    if ($skipped.counts.Skip -ne 2) { throw 'Skipping the only step must not import its unused dependency.' }

    $automaticRequest = $oneStepRequest.Clone()
    $automaticRequest.alwaysOverwrite = $true
    $automatic = Invoke-FixtureOperation -Name 'automatic-guid' -Action Import -Request $automaticRequest -Session $policySession
    if ($automatic.counts.Update -ne 1 -or $automatic.counts.Create -ne 1) { throw 'Always-overwrite did not allow the GUID update.' }
    Remove-Item -LiteralPath "$env:MARKET_TEST_LOG.steps"
    $changedContent = $contentMetadata | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    $changedContent.versions[0].hash = 'different-hash'
    $changedContent | ConvertTo-Json -Depth 10 | Set-Content "$env:MARKET_TEST_LOG.existing"
    $scan = Invoke-FixtureOperation -Name 'scan-skip-content' -Action Preflight -Request $request -Session $policySession
    $applyRequest.planId = $scan.planId
    $applyRequest.decisions = @(@{ key = "ContentItem/$contentId"; action = 'Skip' })
    $before = @(Get-Content $env:MARKET_TEST_LOG).Count
    $skipped = Invoke-FixtureOperation -Name 'skip-content' -Action Import -Request $applyRequest -Session $policySession
    Assert-NoFixtureWrites -Since $before
    if ($skipped.counts.Skip -ne 3) { throw 'Skipping changed content must skip both dependent steps.' }
    Remove-Item -LiteralPath "$env:MARKET_TEST_LOG.existing"
    Write-Host 'PASS: always-overwrite matches GUIDs; declined content skips dependent steps; skipped steps do not import unused content'

    $otherId = 'c0bfca9c-b7ca-440e-ad83-c9959455d94a'
    @{ id = $otherId; name = 'First' } | ConvertTo-Json | Set-Content "$env:MARKET_TEST_LOG.steps"
    $scan = Invoke-FixtureOperation -Name 'scan-name' -Action Preflight -Request $oneStepRequest -Session $policySession
    $applyRequest.planId = $scan.planId
    $applyRequest.alwaysOverwrite = $true
    $applyRequest.decisions = @()
    $before = @(Get-Content $env:MARKET_TEST_LOG).Count
    $caught = $false
    try { Invoke-FixtureOperation -Name 'name-without-approval' -Action Import -Request $applyRequest -Session $policySession | Out-Null }
    catch {
        if ($_.Exception.Message -notlike '*Separate confirmation is required*') { throw }
        $caught = $true
    }
    if (-not $caught) { throw 'Always-overwrite bypassed a name-only collision.' }
    Assert-NoFixtureWrites -Since $before
    $applyRequest.decisions = @(@{ key = "StepDefinition/$($stepIds[0])"; action = 'Create'; approvedNameIds = @($otherId) })
    $applied = Invoke-FixtureOperation -Name 'approved-name' -Action Import -Request $applyRequest -Session $policySession
    if ($applied.counts.Update -ne 0 -or $applied.counts.Create -ne 2) { throw 'A name-only collision must create under the incoming ID, never update the existing ID.' }
    Remove-Item -LiteralPath "$env:MARKET_TEST_LOG.steps"

    $scan = Invoke-FixtureOperation -Name 'scan-race' -Action Preflight -Request $oneStepRequest -Session $policySession
    @{ id = $stepIds[0]; name = 'First' } | ConvertTo-Json | Set-Content "$env:MARKET_TEST_LOG.steps"
    $applyRequest.planId = $scan.planId
    $applyRequest.decisions = @()
    $before = @(Get-Content $env:MARKET_TEST_LOG).Count
    $caught = $false
    try { Invoke-FixtureOperation -Name 'race' -Action Import -Request $applyRequest -Session $policySession | Out-Null }
    catch {
        if ($_.Exception.Message -notlike '*changed after scanning*') { throw }
        $caught = $true
    }
    if (-not $caught) { throw 'A newly appeared GUID did not require a new scan.' }
    Assert-NoFixtureWrites -Since $before
    Remove-Item -LiteralPath "$env:MARKET_TEST_LOG.steps"
    'read failure' | Set-Content "$env:MARKET_TEST_LOG.scan-error"
    $caught = $false
    try { Invoke-FixtureOperation -Name 'scan-error' -Action Preflight -Request $oneStepRequest -Session $policySession | Out-Null }
    catch {
        if ($_.Exception.Message -notlike '*Fixture inventory read failed*') { throw }
        $caught = $true
    }
    if (-not $caught) { throw 'A failed server scan was reported as successful.' }
    Assert-NoFixtureWrites -Since $before
    Remove-Item -LiteralPath "$env:MARKET_TEST_LOG.scan-error"
    Write-Host 'PASS: name-only collisions require independent approval, IDs are not remapped, and stale/failed scans make no writes'

    $connectionRun = Join-Path $root 'connection'
    New-Item -ItemType Directory -Path $connectionRun | Out-Null
    $request | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $connectionRun 'request.json')
    [Console]::SetIn([IO.StringReader]::new("test-passcode`n"))
    & $worker -Action Connect -WorkDirectory $connectionRun
    $connection = Get-Content (Join-Path $connectionRun 'result.json') -Raw | ConvertFrom-Json
    if ($connection.server -ne $request.server -or -not $connection.checkedAt -or
        (@(Get-Content $env:MARKET_TEST_LOG | Select-Object -Last 2) -join ',') -ne 'connect,read') {
        throw 'A connection must verify authenticated metadata access.'
    }
    Write-Host 'PASS: connection verified using a read-only server operation'

    # Exercise the actual process/pipe protocol used by the app, not just flags.
    $harness = Join-Path $root 'SessionHarness.ps1'
    $harnessText = @'
param($Worker, $Directory, $Fixtures)
$global:MarketTestFixtures = $Fixtures
'@
    foreach ($functionName in @('Invoke-WebRequest', 'Invoke-RestMethod')) {
        $definition = (Get-Item "function:\$functionName").Definition
        $harnessText += "`nfunction global:$functionName {`n$definition`n}`n"
    }
    $harnessText += "`n& `$Worker -Action Session -WorkDirectory `$Directory`n"
    $harnessText | Set-Content -LiteralPath $harness
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = Join-Path $PSHOME 'pwsh.exe'
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    foreach ($argument in @('-NoProfile', '-NonInteractive', '-File', $harness, '-Worker', $worker, '-Directory', $root, '-Fixtures', $global:MarketTestFixtures)) {
        $info.ArgumentList.Add($argument)
    }
    $sessionProcess = [Diagnostics.Process]::new()
    $sessionProcess.StartInfo = $info
    $null = $sessionProcess.Start()
    $outputTask = $sessionProcess.StandardOutput.ReadToEndAsync()
    $errorTask = $sessionProcess.StandardError.ReadToEndAsync()
    $callsBeforeSession = @(Get-Content $env:MARKET_TEST_LOG).Count
    $number = 0
    foreach ($sessionAction in @('Connect', 'Connect', 'Import', 'Import', 'ForbiddenImport', 'Connect', 'ExpiredConnect', 'Connect')) {
        $number++
        $operationRun = Join-Path $root "session-$number"
        New-Item -ItemType Directory -Path $operationRun | Out-Null
        $request | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $operationRun 'request.json')
        $operationAction = $sessionAction
        if ($sessionAction -eq 'ExpiredConnect') {
            'expired' | Set-Content -LiteralPath "$env:MARKET_TEST_LOG.expired"
            $operationAction = 'Connect'
        }
        if ($sessionAction -eq 'ForbiddenImport') {
            'forbidden' | Set-Content -LiteralPath "$env:MARKET_TEST_LOG.forbidden"
            $operationAction = 'Import'
        }
        @{ action = $operationAction; workDirectory = $operationRun; passcode = 'test-passcode'; resetConnection = $false } |
            ConvertTo-Json -Compress | ForEach-Object { $sessionProcess.StandardInput.WriteLine($_) }
        $sessionProcess.StandardInput.Flush()
        $completionPath = Join-Path $operationRun 'completion.json'
        for ($i = 0; $i -lt 100 -and -not (Test-Path -LiteralPath $completionPath); $i++) {
            if ($sessionProcess.HasExited) { throw "Session worker exited unexpectedly: $($errorTask.GetAwaiter().GetResult())" }
            Start-Sleep -Milliseconds 100
        }
        if (-not (Test-Path -LiteralPath $completionPath)) { throw 'Session operation did not complete.' }
        $completion = Get-Content -LiteralPath $completionPath -Raw | ConvertFrom-Json
        if ($sessionAction -eq 'ForbiddenImport') {
            Remove-Item -LiteralPath "$env:MARKET_TEST_LOG.forbidden"
            if ($completion.success -or $completion.errorKind -ne 'ImportForbidden' -or
                $completion.errorMessage -notlike '*server refused this write*DeployR permission*' -or
                $completion.connection.server -ne $request.server -or -not $completion.connection.checkedAt) {
                throw 'A forbidden write must preserve the connection and report permission guidance.'
            }
            if (Test-Path -LiteralPath (Join-Path $operationRun 'result.json')) { throw 'Forbidden import produced a successful result.' }
            continue
        }
        if ($sessionAction -eq 'ExpiredConnect') {
            Remove-Item -LiteralPath "$env:MARKET_TEST_LOG.expired"
            if ($completion.success) { throw 'An expired session was reported as connected.' }
            if (@(Get-Content $env:MARKET_TEST_LOG | Select-Object -Skip $callsBeforeSession | Where-Object { $_ -eq 'connect' }).Count -ne 1) {
                throw 'An expired session silently started sign-in again.'
            }
            continue
        }
        if (-not $completion.success) {
            throw "Session operation failed: $(Get-Content (Join-Path $operationRun 'activity.log') -Raw)"
        }
    }
    $sessionCalls = @(Get-Content $env:MARKET_TEST_LOG | Select-Object -Skip $callsBeforeSession)
    if (($sessionCalls -join ',') -ne 'connect,read,read,read,content,step,step,read,content,step,step,read,read,connect,read') {
        throw "Repeated operations did not reuse authentication: $($sessionCalls -join ',')"
    }
    $sessionProcess.StandardInput.Close()
    if (-not $sessionProcess.WaitForExit(10000)) { throw 'Idle session worker did not exit after the pipe closed.' }
    if ($sessionProcess.ExitCode -ne 0) { throw $errorTask.GetAwaiter().GetResult() }
    $null = $outputTask.GetAwaiter().GetResult()
    $sessionProcess.Dispose()
    $sessionProcess = $null
    Write-Host 'PASS: repeated Connect and Import requests reuse actual module authentication with a single sign-in'
    Write-Host 'PASS: expired sessions fail without prompting and permit explicit reconnection'
    Write-Host 'PASS: forbidden imports report permissions without losing authentication or importing dependent steps'

    $deniedRun = Join-Path $root 'connection-denied'
    New-Item -ItemType Directory -Path $deniedRun | Out-Null
    $request | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $deniedRun 'request.json')
    $env:MARKET_TEST_DENY_READ = 'true'
    'test-passcode' | & (Join-Path $PSHOME 'pwsh.exe') -NoProfile -NonInteractive -File $worker -Action Connect -WorkDirectory $deniedRun 2>&1 | Out-Null
    $env:MARKET_TEST_DENY_READ = $originalDenyRead
    if ($LASTEXITCODE -eq 0 -or (Test-Path -LiteralPath (Join-Path $deniedRun 'result.json'))) {
        throw 'A failed server read must not produce a connected result.'
    }
    Write-Host 'PASS: metadata authorization failure is not reported as connected'

    # Use a native file with version resources to exercise actual version detection.
    $clientFixture = Join-Path $global:MarketTestFixtures 'client'
    $fixtureModule = Join-Path $clientFixture 'PSModules\DeployR.Utility'
    New-Item -ItemType Directory -Path $fixtureModule -Force | Out-Null
    "@{ ModuleVersion = '9.8.7'; RootModule = 'DeployR.Utility.psm1' }" | Set-Content (Join-Path $fixtureModule 'DeployR.Utility.psd1')
    Copy-Item -LiteralPath $module -Destination (Join-Path $fixtureModule 'DeployR.Utility.psm1')
    Copy-Item -LiteralPath (Join-Path $PSHOME 'pwsh.exe') -Destination (Join-Path $clientFixture 'TwoPint.DeployR.ClientEngine.dll')
    . (Join-Path (Split-Path $PSScriptRoot) 'MarketClient.ps1')
    $clientInfo = Get-MarketClientInfo -ModulePath $fixtureModule
    if ($clientInfo.moduleVersion -ne '9.8.7' -or -not $clientInfo.clientVersion) { throw 'Version detection failed.' }
    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        $dataRoot = Join-Path $root 'data'
        foreach ($attempt in @(1, 2)) {
            $setupRun = Join-Path $root "setup-$attempt"
            New-Item -ItemType Directory -Path $setupRun | Out-Null
            @{ server = $request.server; dataRoot = $dataRoot } | ConvertTo-Json | Set-Content (Join-Path $setupRun 'request.json')
            & $worker -Action SetupClient -WorkDirectory $setupRun
            $setupResult = Get-Content (Join-Path $setupRun 'result.json') -Raw | ConvertFrom-Json
            $expectedRoot = Join-Path $dataRoot "Clients\$($clientInfo.clientVersion)"
            $expectedModule = Join-Path $expectedRoot 'PSModules\DeployR.Utility\DeployR.Utility.psd1'
            $tag = Get-Content (Join-Path $expectedRoot 'market-client.json') -Raw | ConvertFrom-Json
            if ($setupResult.modulePath -ne $expectedModule -or $tag.modulePath -ne $expectedModule -or
                $tag.moduleVersion -ne '9.8.7' -or $tag.clientVersion -ne $clientInfo.clientVersion -or
                $tag.server -ne $request.server -or -not $tag.downloadedAt -or
                (Test-Path (Join-Path $setupRun 'client-extracted'))) {
                throw 'Client setup did not persist version metadata under the version-named folder.'
            }
        }
        if (@(Get-ChildItem (Join-Path $dataRoot 'Clients') -Directory).Count -ne 1) { throw 'Repeat setup should reuse the existing version.' }
        Write-Host 'PASS: version-named client setup, version tagging, and reuse'
    }
    else {
        Write-Host 'SKIP: client setup requires administrator rights; version detection passed'
    }

    # Run the failure case in another process because the worker exits on errors.
    $badRun = Join-Path $root 'bad-run'
    New-Item -ItemType Directory -Path $badRun | Out-Null
    $definitions[0].jsonFile = 'StepDefJSONs/../../outside.json'
    @{ stepDefinitions = @($definitions[0]) } | ConvertTo-Json -Depth 10 | Set-Content $manifestPath
    $request.ids = @($stepIds[0])
    $request.downloadPath = Join-Path $root 'bad-downloads'
    $request | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $badRun 'request.json')
    'test-passcode' | & (Join-Path $PSHOME 'pwsh.exe') -NoProfile -NonInteractive -File $worker -Action Import -WorkDirectory $badRun 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0 -or (Test-Path -LiteralPath $request.downloadPath)) {
        throw 'Traversal path was not rejected before downloading.'
    }
    Write-Host 'PASS: path traversal rejected before downloading'
}
finally {
    if ($null -ne $sessionProcess) {
        if (-not $sessionProcess.HasExited) {
            Stop-Process -Id $sessionProcess.Id -Force
            $sessionProcess.WaitForExit()
        }
        $sessionProcess.Dispose()
    }
    [Console]::SetIn($originalInput)
    $env:MARKET_TEST_LOG = $originalLog
    $env:MARKET_TEST_DENY_READ = $originalDenyRead
    Remove-Item function:\Invoke-WebRequest -ErrorAction SilentlyContinue
    Remove-Item function:\Invoke-RestMethod -ErrorAction SilentlyContinue
    Remove-Item function:\Expand-WindowsImage -ErrorAction SilentlyContinue
    Remove-Variable MarketTestFixtures -Scope Global -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $root -Recurse -Force
}
