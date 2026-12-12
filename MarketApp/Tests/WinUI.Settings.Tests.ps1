#Requires -Version 7.0

<#
.SYNOPSIS
    Exercises the published WinUI app with an isolated data folder and mock server.
.DESCRIPTION
    Requires an interactive Windows desktop, PowerShell 7, and a published x64
    WinUI app. Tests actual native controls, conflict dialogs, theme persistence,
    saved-passcode compatibility, cancellation, and connection status. No real
    DeployR server is contacted. Temporary settings and mock server data are removed.
.PARAMETER ExePath
    Path to the published DeployRMarket.exe.
.EXAMPLE
    .\Tests\WinUI.Settings.Tests.ps1
.NOTES
    Author: Copilot
    Created: 2026-12-11
    Change History:
    2026-12-11 - Verify the native WinUI app and existing worker operate together.
    2026-12-11 - Verify connection-gated server navigation and boot-image content references.
    2026-12-11 - Verify selected content-item details show item and version tags.
    2026-12-11 - Verify boot-image content links select the referenced content item.
    2026-12-11 - Verify activation and confirmed bulk tag/status edits on explicitly selected rows.
#>

[CmdletBinding()]
param(
    [string]$ExePath = (Join-Path (Split-Path $PSScriptRoot) 'WinUI\artifacts\win-x64\DeployRMarket.exe')
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient
if (-not (Test-Path -LiteralPath $ExePath -PathType Leaf)) { throw 'Publish the WinUI app before running its UI tests.' }
$root = Join-Path ([IO.Path]::GetTempPath()) "DeployRMarketWinUITests-$([guid]::NewGuid().ToString('N'))"
$data = Join-Path $root 'DeployRMarket'
$originalProgramData = $env:ProgramData
$originalFixture = $env:MARKET_NATIVE_UI_ROOT
$process = $null
$env:ProgramData = $root
$env:MARKET_NATIVE_UI_ROOT = $root
$definitionId = 'f773b057-22c4-4a8e-bbcc-a98919189b9e'

function Find-Control {
    param($Parent, [string]$Property, [string]$Value)
    if ($null -eq $Parent) { return $null }
    $propertyId = if ($Property -eq 'Id') { [Windows.Automation.AutomationElement]::AutomationIdProperty } else { [Windows.Automation.AutomationElement]::NameProperty }
    $condition = [Windows.Automation.PropertyCondition]::new($propertyId, $Value)
    return $Parent.FindFirst([Windows.Automation.TreeScope]::Descendants, $condition)
}

function Invoke-Control {
    param($Window, [string]$Property, [string]$Value)
    $control = $null
    for ($i = 0; $i -lt 100; $i++) {
        $control = Find-Control $Window $Property $Value
        if ($null -ne $control -and $control.Current.IsEnabled) { break }
        Start-Sleep -Milliseconds 100
    }
    if ($null -eq $control -or -not $control.Current.IsEnabled) { throw "Control '$Value' did not become available." }
    $control.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
}

function Wait-Text {
    param($Window, [string]$Id, [string]$Pattern)
    for ($i = 0; $i -lt 100; $i++) {
        $control = Find-Control $Window 'Id' $Id
        if ($null -ne $control) {
            $value = $null
            $text = if ($control.TryGetCurrentPattern([Windows.Automation.ValuePattern]::Pattern, [ref]$value)) { $value.Current.Value } else { $control.Current.Name }
            if ($text -like $Pattern) { return }
        }
        Start-Sleep -Milliseconds 200
    }
    throw "Control '$Id' did not match '$Pattern'. Last text: $text"
}

function Invoke-DialogAction {
    param($Window, [string]$Title, [string]$Button)
    for ($i = 0; $i -lt 100; $i++) {
        $titleControl = Find-Control $Window 'Name' $Title
        $dialogParent = $titleControl
        while ($null -ne $dialogParent) {
            $buttonControl = Find-Control $dialogParent 'Name' $Button
            if ($null -ne $buttonControl -and $buttonControl.Current.IsEnabled) {
                $buttonControl.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
                return
            }
            $dialogParent = [Windows.Automation.TreeWalker]::RawViewWalker.GetParent($dialogParent)
        }
        Start-Sleep -Milliseconds 200
    }
    throw "Dialog '$Title' with '$Button' did not appear."
}

function Set-Field {
    param($Window, [string]$Id, [string]$Value)
    Wait-Text $Window $Id '*'
    (Find-Control $Window 'Id' $Id).GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).SetValue($Value)
}

function Select-Navigation {
    param($Window, [string]$Property, [string]$Value)
    $control = $null
    for ($i = 0; $i -lt 100; $i++) {
        $control = Find-Control $Window $Property $Value
        if ($null -ne $control -and $control.Current.IsEnabled) { break }
        Start-Sleep -Milliseconds 100
    }
    if ($null -eq $control -or -not $control.Current.IsEnabled) { throw "Navigation '$Value' did not become available." }
    $control.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
    if ($Property -eq 'Name' -and $Value -eq 'Settings') { Wait-Text $Window 'ServerBox' '*' }
}

function Toggle-Checkbox {
    param($Window, [string]$Id)
    (Find-Control $Window 'Id' $Id).GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Toggle()
}

function Select-ComboValue {
    param($Window, [string]$Id, [string]$Value)
    Wait-Text $Window $Id '*'
    $combo = Find-Control $Window 'Id' $Id
    $combo.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    (Find-Control $Window 'Name' $Value).GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
    $combo.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Collapse()
}

function Start-Window {
    $script:process = Start-Process -FilePath $ExePath -PassThru
    $condition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ProcessIdProperty, $script:process.Id)
    for ($i = 0; $i -lt 100; $i++) {
        Start-Sleep -Milliseconds 200
        if ($script:process.HasExited) { throw "The native app exited during startup: $($script:process.ExitCode)" }
        $windows = [Windows.Automation.AutomationElement]::RootElement.FindAll([Windows.Automation.TreeScope]::Children, $condition)
        foreach ($candidate in $windows) {
            if ($candidate.Current.Name -ne 'DeployR Market') { continue }
            if ($null -ne (Find-Control $candidate 'Id' 'ConnectButton')) { return $candidate }
        }
    }
    $diagnostic = foreach ($candidate in $windows) {
        if ($candidate.Current.Name -ne 'DeployR Market') { continue }
        $textCondition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::Text)
        $texts = @($candidate.FindAll([Windows.Automation.TreeScope]::Descendants, $textCondition) | ForEach-Object { $_.Current.Name })
        "$($candidate.Current.Name): $($texts -join ' | ')"
    }
    throw "The WinUI window did not appear. $($diagnostic -join '; ')"
}

function Close-Window {
    param($Window)
    for ($i = 0; $i -lt 50; $i++) {
        if ((Find-Control $Window 'Id' 'ConnectButton').Current.IsEnabled) { break }
        Start-Sleep -Milliseconds 100
    }
    $Window.GetCurrentPattern([Windows.Automation.WindowPattern]::Pattern).Close()
    if (-not $script:process.WaitForExit(10000)) { throw 'The native app could not close normally.' }
    if ($script:process.ExitCode -ne 0) { throw "The native app exited with code $($script:process.ExitCode)." }
    $script:process.Dispose()
    $script:process = $null
}

function Start-Import {
    param($Window)
    Invoke-Control $Window 'Id' 'ImportButton'
    Invoke-DialogAction $Window 'Import selected steps?' 'Scan & import'
}

try {
    $module = Join-Path $root 'client\PSModules\DeployR.Utility'
    New-Item -ItemType Directory -Path $module, $data -Force | Out-Null
    "@{ ModuleVersion = '9.8.7'; RootModule = 'DeployR.Utility.psm1' }" | Set-Content (Join-Path $module 'DeployR.Utility.psd1')
    @'
$script:authenticated = $false
function Connect-DeployR {
    [CmdletBinding()] param($Url, $Passcode)
    if ($Url -eq 'https://waiting.test:7281') {
        'waiting' | Set-Content (Join-Path $env:MARKET_NATIVE_UI_ROOT 'waiting')
        Start-Sleep -Seconds 120
    }
    if ($Url -ne 'https://example.test:7281' -or $Passcode -ne 'fixture-ui-passcode') { throw 'Fixture authentication rejected.' }
    Add-Content (Join-Path $env:MARKET_NATIVE_UI_ROOT 'connect.log') 'connect'
    $script:authenticated = $true
}
function Get-DeployRMetadata {
    [CmdletBinding()] param($Type, $Id, $Version)
    if (-not $script:authenticated) { throw 'Fixture authentication was lost.' }
    if ($Type -eq 'StepDefinition') {
        Get-Content (Join-Path $env:MARKET_NATIVE_UI_ROOT 'server-steps.json') -Raw | ConvertFrom-Json
    }
    elseif ($Type -eq 'ContentItem') {
        $item = Get-Content (Join-Path $env:MARKET_NATIVE_UI_ROOT 'server-content-item.json') -Raw | ConvertFrom-Json
        if ($Id) {
            $item | Add-Member -NotePropertyName versions -NotePropertyValue @(
                Get-Content (Join-Path $env:MARKET_NATIVE_UI_ROOT 'server-content-versions.json') -Raw | ConvertFrom-Json
            ) -Force
        }
        return $item
    }
    elseif ($Type -eq 'ContentItemVersion') {
        Get-Content (Join-Path $env:MARKET_NATIVE_UI_ROOT 'server-content-versions.json') -Raw | ConvertFrom-Json |
            Where-Object versionNo -eq $Version
    }
    elseif ($Type -eq 'BootImage') {
        [pscustomobject]@{
            id = '00000003-0000-0000-0000-000000000001'; name = 'Windows PE x64'
            architecture = 'x64'; platform = 'Windows'; status = 'Generated'
            relativePath = 'Content/Boot/winpe_amd64.wim'; lastGenerationStatus = 'Generated'
            driversContentItem = 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab:1'
        }
    }
}
function Invoke-WebRequest {
    [CmdletBinding()] param($Uri, $Headers, $OutFile, $TimeoutSec)
    if ($Uri -notlike '*/StepDefJSONs/first.json') { throw 'Unexpected fixture download.' }
    Copy-Item (Join-Path $env:MARKET_NATIVE_UI_ROOT 'definition.json') -Destination $OutFile
}
function Import-DeployRStepDefinition {
    [CmdletBinding()] param($SourceFile, [switch]$Force)
    if ($Force) { throw 'Unexpected forced create.' }
    $item = Get-Content $SourceFile -Raw | ConvertFrom-Json
    Add-Content (Join-Path $env:MARKET_NATIVE_UI_ROOT 'writes.log') "create:$($item.id)"
}
function Set-DeployRMetadata {
    [CmdletBinding()] param($Type, $Object)
    if (Test-Path (Join-Path $env:MARKET_NATIVE_UI_ROOT 'forbidden')) {
        throw [Net.Http.HttpRequestException]::new('Fixture write forbidden.', $null, [Net.HttpStatusCode]::Forbidden)
    }
    if ($Type -eq 'ContentItem') {
        $Object | ConvertTo-Json -Depth 20 | Set-Content (Join-Path $env:MARKET_NATIVE_UI_ROOT 'server-content-item.json')
        Add-Content (Join-Path $env:MARKET_NATIVE_UI_ROOT 'metadata-writes.log') 'item'
        return
    }
    if ($Type -eq 'ContentItemVersion') {
        $versions = @(Get-Content (Join-Path $env:MARKET_NATIVE_UI_ROOT 'server-content-versions.json') -Raw | ConvertFrom-Json)
        $versions = @($versions | ForEach-Object { if ($_.versionNo -eq $Object.versionNo) { $Object } else { $_ } })
        ConvertTo-Json -InputObject $versions -Depth 20 | Set-Content (Join-Path $env:MARKET_NATIVE_UI_ROOT 'server-content-versions.json')
        Add-Content (Join-Path $env:MARKET_NATIVE_UI_ROOT 'metadata-writes.log') "version:$($Object.versionNo)"
        return
    }
    Add-Content (Join-Path $env:MARKET_NATIVE_UI_ROOT 'writes.log') "update:$($Object.id)"
}
'@ | Set-Content (Join-Path $module 'DeployR.Utility.psm1')
    Copy-Item (Join-Path $PSHOME 'pwsh.exe') (Join-Path $root 'client\TwoPint.DeployR.ClientEngine.dll')
    $step = @{ id = $definitionId; name = 'WMI Explorer fixture' }
    $step | ConvertTo-Json | Set-Content (Join-Path $root 'definition.json')
    $step | ConvertTo-Json | Set-Content (Join-Path $root 'server-steps.json')
    @{
        id = 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab'; name = 'WinPE Driver Pack'
        contentItemType = 'Folder'; contentItemPurpose = 'Drivers'; tags = @('WinPE', 'Drivers')
    } | ConvertTo-Json | Set-Content (Join-Path $root 'server-content-item.json')
    @(
        @{ id = [guid]::NewGuid().ToString(); contentItemId = 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab'; versionNo = 1; status = 'Active'; tags = @('production') }
        @{ id = [guid]::NewGuid().ToString(); contentItemId = 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab'; versionNo = 2; status = 'In_Development'; tags = @() }
    ) | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $root 'server-content-versions.json')
    @{ stepDefinitions = @(
        @{ id = $definitionId; name = $step.name; jsonFile = 'StepDefJSONs/first.json'; referencedContentItems = @() },
        @{ id = '753771ea-0a3b-4e34-9931-301e0971c3c3'; name = 'Other fixture'; jsonFile = 'StepDefJSONs/second.json'; referencedContentItems = @() }
    ) } | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $data 'StepDefinitions.json')
    $settingsFile = Join-Path $data 'settings.json'
    @{
        server = 'https://example.test:7281'; downloadPath = (Join-Path $root 'downloads')
        modulePath = $module; theme = 'Dark'; alwaysOverwrite = $false; savePasscode = $true
        protectedPasscode = ('fixture-ui-passcode' | ConvertTo-SecureString -AsPlainText -Force | ConvertFrom-SecureString)
    } | ConvertTo-Json | Set-Content $settingsFile

    $window = Start-Window
    Wait-Text $window 'VersionText' '*Client:*Module: 9.8.7*'
    foreach ($id in @('ServerStepsNav', 'ServerContentNav', 'ServerBootNav', 'ContentEditNav')) {
        if ((Find-Control $window 'Id' $id).Current.IsEnabled) { throw 'Server navigation was enabled before connecting.' }
    }
    Invoke-Control $window 'Id' 'ConnectButton'
    Wait-Text $window 'ConnectionText' 'Connected to https://example.test:7281*'
    Select-Navigation $window 'Id' 'ServerStepsNav'
    Wait-Text $window 'ServerCount' '1 of 1 server item(s)'
    Set-Field $window 'ServerSearchBox' 'no matching server step'
    Wait-Text $window 'ServerCount' 'No items match your search.'
    Set-Field $window 'ServerSearchBox' ''
    Wait-Text $window 'ServerCount' '1 of 1 server item(s)'
    Select-Navigation $window 'Id' 'ServerContentNav'
    Wait-Text $window 'ServerCount' '1 of 1 server item(s)'
    $serverList = Find-Control $window 'Id' 'ServerList'
    $itemCondition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::ListItem)
    $serverRow = $serverList.FindFirst([Windows.Automation.TreeScope]::Descendants, $itemCondition)
    $serverRow.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
    Wait-Text $window 'ServerDetailText' '*Content item tags: WinPE, Drivers*'
    Wait-Text $window 'ContentVersion_1' 'Active | Tags: production'
    Wait-Text $window 'ContentVersion_2' 'In_Development | Tags: None'
    Select-Navigation $window 'Id' 'ServerBootNav'
    Wait-Text $window 'ServerDetailText' '*Relative path: Content/Boot/winpe_amd64.wim*'
    if ($null -eq (Find-Control $window 'Name' 'WinPE Driver Pack  |  v1')) { throw 'Native boot reference did not show its name and assigned version.' }
    if ($null -eq (Find-Control $window 'Name' 'Not set')) { throw 'Unassigned native boot references were not displayed.' }
    if ((Find-Control $window 'Name' 'Not set').Current.IsEnabled) { throw 'An unassigned boot reference was clickable.' }
    Invoke-Control $window 'Name' 'WinPE Driver Pack  |  v1'
    Wait-Text $window 'ServerDetailText' '*Content item tags: WinPE, Drivers*'
    Wait-Text $window 'ContentVersion_1' 'Active | Tags: production'
    $contentNav = Find-Control $window 'Id' 'ServerContentNav'
    if (-not $contentNav.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Current.IsSelected) {
        throw 'Clicking a boot reference did not navigate to content items.'
    }
    Invoke-Control $window 'Id' 'ActivateVersionButton'
    Invoke-DialogAction $window 'Apply content metadata changes?' 'Cancel'
    if (Test-Path (Join-Path $root 'metadata-writes.log')) { throw 'Cancelling activation wrote metadata.' }
    Invoke-Control $window 'Id' 'ActivateVersionButton'
    Invoke-DialogAction $window 'Apply content metadata changes?' 'Apply changes'
    Wait-Text $window 'ContentVersion_2' 'Active | Tags: None'
    if ((Get-Content (Join-Path $root 'metadata-writes.log')) -ne 'version:2') { throw 'Activation did not update only the selected version.' }
    $fixtureVersions = @(Get-Content (Join-Path $root 'server-content-versions.json') -Raw | ConvertFrom-Json)
    ($fixtureVersions | Where-Object versionNo -eq 2).status = 'In_Development'
    ConvertTo-Json -InputObject $fixtureVersions -Depth 10 | Set-Content (Join-Path $root 'server-content-versions.json')
    Select-Navigation $window 'Id' 'ContentEditNav'
    Wait-Text $window 'ContentEditCount' '0 selected | 3 visible item/version row(s)'
    $editList = Find-Control $window 'Id' 'ContentEditList'
    $editRows = $editList.FindAll([Windows.Automation.TreeScope]::Descendants, $itemCondition)
    foreach ($row in $editRows) {
        if ($null -ne (Find-Control $row 'Name' 'WinPE Driver Pack - item tags') -or
            $null -ne (Find-Control $row 'Name' 'WinPE Driver Pack - v2')) {
            $row.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).AddToSelection()
        }
    }
    Wait-Text $window 'ContentEditCount' '2 selected*'
    Select-ComboValue $window 'ContentEditStatus' 'Active'
    Select-ComboValue $window 'ContentEditTagMode' 'Add tags'
    Set-Field $window 'ContentEditTags' 'bulk-tag'
    Invoke-Control $window 'Id' 'ContentEditApply'
    Invoke-DialogAction $window 'Apply content metadata changes?' 'Cancel'
    if (@(Get-Content (Join-Path $root 'metadata-writes.log')).Count -ne 1) { throw 'Cancelling bulk edit wrote metadata.' }
    Invoke-Control $window 'Id' 'ContentEditApply'
    Invoke-DialogAction $window 'Apply content metadata changes?' 'Apply changes'
    Wait-Text $window 'ActivityBox' '*Updated: 2, unchanged: 0, failed: 0.*'
    $savedContent = Get-Content (Join-Path $root 'server-content-item.json') -Raw | ConvertFrom-Json
    $savedVersions = @(Get-Content (Join-Path $root 'server-content-versions.json') -Raw | ConvertFrom-Json)
    if ('bulk-tag' -notin $savedContent.tags -or
        ($savedVersions | Where-Object versionNo -eq 2).status -ne 'Active' -or
        'bulk-tag' -notin ($savedVersions | Where-Object versionNo -eq 2).tags -or
        (($savedVersions | Where-Object versionNo -eq 1).tags -join ',') -ne 'production') {
        throw 'Bulk edits did not preserve the unselected version or apply tags/status to the selected rows.'
    }
    Select-Navigation $window 'Id' 'StepsNav'
    Invoke-Control $window 'Id' 'ConnectButton'
    Wait-Text $window 'ConnectionText' 'Connected to https://example.test:7281*'
    if (@(Get-Content (Join-Path $root 'connect.log')).Count -ne 1) { throw 'Native Connect did not reuse authentication.' }
    Set-Field $window 'SearchBox' 'WMI'
    Start-Sleep -Milliseconds 400
    $list = Find-Control $window 'Id' 'CatalogList'
    $condition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::ListItem)
    $rows = $list.FindAll([Windows.Automation.TreeScope]::Descendants, $condition)
    if ($rows.Count -ne 1) { throw "Search did not filter the native catalog to one row: $($rows.Count)." }
    $rows[0].GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
    Start-Import $window
    Invoke-DialogAction $window 'Overwrite matching GUID?' 'Skip'
    Wait-Text $window 'ActivityBox' '*Import complete.*skipped: 1*'
    if (Test-Path (Join-Path $root 'writes.log')) { throw 'Skipping a native overwrite made a server write.' }
    Start-Import $window
    Invoke-DialogAction $window 'Overwrite matching GUID?' 'Cancel import'
    Start-Sleep -Milliseconds 400
    if (Test-Path (Join-Path $root 'writes.log')) { throw 'Cancelling a native overwrite made a server write.' }
    Start-Import $window
    Invoke-DialogAction $window 'Overwrite matching GUID?' 'Overwrite'
    Wait-Text $window 'ActivityBox' '*Import complete.*updated: 1*'
    if ((Get-Content (Join-Path $root 'writes.log') | Select-Object -Last 1) -ne "update:$definitionId") { throw 'Native overwrite did not update directly.' }

    Select-Navigation $window 'Name' 'Settings'
    Toggle-Checkbox $window 'OverwriteBox'
    Toggle-Checkbox $window 'SavePasscodeBox'
    $theme = Find-Control $window 'Id' 'ThemeBox'
    $theme.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    Start-Sleep -Milliseconds 200
    (Find-Control $window 'Name' 'Light').GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
    $theme.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Collapse()
    $scrollParent = [Windows.Automation.TreeWalker]::RawViewWalker.GetParent($theme)
    $scrolled = $false
    while ($null -ne $scrollParent) {
        $scroll = $null
        if ($scrollParent.TryGetCurrentPattern([Windows.Automation.ScrollPattern]::Pattern, [ref]$scroll) -and $scroll.Current.VerticallyScrollable) {
            $scroll.SetScrollPercent(-1, 100)
            $scrolled = $true
            break
        }
        $scrollParent = [Windows.Automation.TreeWalker]::RawViewWalker.GetParent($scrollParent)
    }
    if (-not $scrolled) { throw 'The settings scroll container was not accessible.' }
    Start-Sleep -Milliseconds 200
    Invoke-Control $window 'Id' 'SaveButton'
    for ($i = 0; $i -lt 40; $i++) {
        Start-Sleep -Milliseconds 100
        $saved = Get-Content $settingsFile -Raw | ConvertFrom-Json
        if ($saved.theme -eq 'Light' -and $saved.alwaysOverwrite -eq $true -and $saved.savePasscode -eq $false) { break }
    }
    if ($saved.protectedPasscode -or $saved.theme -ne 'Light' -or $saved.alwaysOverwrite -ne $true) { throw 'Native settings changes were not persisted.' }
    Select-Navigation $window 'Id' 'StepsNav'
    @{ id = 'c0bfca9c-b7ca-440e-ad83-c9959455d94a'; name = $step.name } | ConvertTo-Json | Set-Content (Join-Path $root 'server-steps.json')
    Start-Import $window
    Invoke-DialogAction $window 'Same name, different GUID' 'Skip'
    Wait-Text $window 'ActivityBox' '*Import complete.*skipped: 1*'
    if (@(Get-Content (Join-Path $root 'writes.log')).Count -ne 1) { throw 'Always-overwrite bypassed name-only confirmation.' }
    Start-Import $window
    Invoke-DialogAction $window 'Same name, different GUID' 'Continue'
    Wait-Text $window 'ActivityBox' '*Import complete.*Created: 1*'
    if ((Get-Content (Join-Path $root 'writes.log') | Select-Object -Last 1) -ne "create:$definitionId") { throw 'Native name-only approval remapped the GUID.' }
    $step | ConvertTo-Json | Set-Content (Join-Path $root 'server-steps.json')
    'forbidden' | Set-Content (Join-Path $root 'forbidden')
    Start-Import $window
    Wait-Text $window 'ConnectionText' 'Connected to * | Import forbidden (403)'
    if (@(Get-Content (Join-Path $root 'connect.log')).Count -ne 1) { throw 'A forbidden native import triggered sign-in.' }
    Select-Navigation $window 'Id' 'ServerBootNav'
    Wait-Text $window 'ServerDetailText' '*Relative path: Content/Boot/winpe_amd64.wim*'
    Invoke-Control $window 'Name' 'Disconnect'
    Wait-Text $window 'ConnectionText' 'Disconnected*'
    foreach ($id in @('ServerStepsNav', 'ServerContentNav', 'ServerBootNav', 'ContentEditNav')) {
        if ((Find-Control $window 'Id' $id).Current.IsEnabled) { throw 'Server navigation remained enabled after disconnecting.' }
    }
    if ($null -ne (Find-Control $window 'Name' 'WinPE Driver Pack  |  v1')) { throw 'Server references remained visible after disconnecting.' }
    Close-Window $window

    $window = Start-Window
    Wait-Text $window 'VersionText' '*Module: 9.8.7*'
    Select-Navigation $window 'Name' 'Settings'
    $theme = Find-Control $window 'Id' 'ThemeBox'
    $selected = $theme.GetCurrentPattern([Windows.Automation.SelectionPattern]::Pattern).Current.GetSelection()
    if ($selected.Count -ne 1 -or $selected[0].Current.Name -ne 'Light') { throw 'The native theme did not survive a new process.' }
    $overwrite = (Find-Control $window 'Id' 'OverwriteBox').GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern)
    if ($overwrite.Current.ToggleState -ne [Windows.Automation.ToggleState]::On) { throw 'The native overwrite preference was not restored.' }
    Set-Field $window 'ServerBox' 'https://waiting.test:7281'
    Invoke-Control $window 'Id' 'ConnectButton'
    for ($i = 0; $i -lt 100 -and -not (Test-Path (Join-Path $root 'waiting')); $i++) { Start-Sleep -Milliseconds 100 }
    if (-not (Test-Path (Join-Path $root 'waiting'))) { throw 'The native sign-in wait did not start.' }
    Invoke-Control $window 'Name' 'Cancel operation'
    Invoke-DialogAction $window 'Cancel this operation?' 'Cancel operation'
    Wait-Text $window 'ConnectionText' 'Not connected - operation cancelled'
    Close-Window $window
    Remove-Item -LiteralPath (Join-Path $root 'waiting')
    $window = Start-Window
    Wait-Text $window 'VersionText' '*Module: 9.8.7*'
    Invoke-Control $window 'Id' 'ConnectButton'
    for ($i = 0; $i -lt 100 -and -not (Test-Path (Join-Path $root 'waiting')); $i++) { Start-Sleep -Milliseconds 100 }
    if (-not (Test-Path (Join-Path $root 'waiting'))) { throw 'The second native sign-in wait did not start.' }
    $window.GetCurrentPattern([Windows.Automation.WindowPattern]::Pattern).Close()
    Invoke-DialogAction $window 'Close DeployR Market?' 'Cancel operation & close'
    if (-not $process.WaitForExit(10000) -or $process.ExitCode -ne 0) { throw 'The native app could not close during sign-in.' }
    $process.Dispose()
    $process = $null
    Write-Host 'PASS: published WinUI app launches and reads legacy settings, encrypted passcodes, client versions, and cached catalogs'
    Write-Host 'PASS: native search/selection, GUID skip/cancel/overwrite, name-only confirmations, and forbidden-write connection status'
    Write-Host 'PASS: native theme and overwrite persistence, saved-passcode opt-out, cancellation and closing during sign-in'
    Write-Host 'PASS: connection-gated server navigation, server search, boot references, and clearing server views on disconnect'
    Write-Host 'PASS: item/version tags, disabled unassigned references, and boot-reference navigation to selected content'
    Write-Host 'PASS: cancelled/confirmed version activation and bulk item/version tag/status edits preserve unselected versions'
}
catch {
    Write-Host "FAIL: $($_.Exception.Message)"
    throw
}
finally {
    if ($null -ne $process) {
        if (-not $process.HasExited) {
            $workers = Get-CimInstance Win32_Process -Filter "Name = 'pwsh.exe' AND ParentProcessId = $($process.Id)"
            foreach ($child in $workers) { Stop-Process -Id $child.ProcessId -Force -ErrorAction Continue }
            Stop-Process -Id $process.Id -Force
            $null = $process.WaitForExit(10000)
        }
        $process.Dispose()
    }
    $env:ProgramData = $originalProgramData
    $env:MARKET_NATIVE_UI_ROOT = $originalFixture
    Remove-Item -LiteralPath $root -Recurse -Force
}
