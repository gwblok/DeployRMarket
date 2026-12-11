#Requires -Version 7.0

<#
.SYNOPSIS
    Tests settings persistence in the DeployR Market window.
.DESCRIPTION
    Launches the app twice with an isolated ProgramData directory and verifies
    settings persistence and the response to an invalid download folder.
    Requires an interactive Windows desktop and PowerShell 7.
.EXAMPLE
    pwsh -NoProfile -File .\Tests\Settings.Tests.ps1
.NOTES
    Author: Copilot
    Created: 2026-12-10
    Change History:
    2026-12-10 - Test automatic settings persistence and validation.
    2026-12-10 - Test connection indicators and module version availability.
    2026-12-11 - Verify sign-in reuse, cancellation, and closing during sign-in.
    2026-12-11 - Test forbidden import messages and explicit account disconnection.
    2026-12-11 - Verify conflict dialogs, overwrite persistence, and opt-in encrypted passcode round trips.
#>

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient

$appPath = Join-Path (Split-Path $PSScriptRoot) 'MarketApp.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) "DeployRMarketSettingsTests-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $root -ErrorAction Stop | Out-Null
$originalProgramData = $env:ProgramData
$originalConnectLog = $env:MARKET_UI_CONNECT_LOG
$env:MARKET_UI_CONNECT_LOG = Join-Path $root 'connect-calls.log'
$env:ProgramData = $root
$process = $null
$server = 'https://example.test:7281'
$downloads = Join-Path $root 'Downloads'
$modulePath = Join-Path $root 'DeployRMarket\Clients\fixture\PSModules\DeployR.Utility'
$passcode = 'test-passcode-not-for-storage'

function Find-Control {
    param($Parent, [string]$Property, [string]$Value)
    $propertyId = if ($Property -eq 'Name') {
        [System.Windows.Automation.AutomationElement]::NameProperty
    }
    else {
        [System.Windows.Automation.AutomationElement]::AutomationIdProperty
    }
    $condition = [System.Windows.Automation.PropertyCondition]::new($propertyId, $Value)
    return $Parent.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition)
}

function Start-TestWindow {
    $out = Join-Path $root 'stdout.txt'
    $err = Join-Path $root 'stderr.txt'
    $script:process = Start-Process -FilePath (Join-Path $PSHOME 'pwsh.exe') -ArgumentList @('-NoProfile', '-STA', '-File', ('"{0}"' -f $appPath)) -RedirectStandardOutput $out -RedirectStandardError $err -PassThru
    $condition = [System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::ProcessIdProperty, $script:process.Id)
    for ($i = 0; $i -lt 40; $i++) {
        Start-Sleep -Milliseconds 500
        $script:process.Refresh()
        if ($script:process.HasExited) { break }
        $windows = [System.Windows.Automation.AutomationElement]::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children, $condition)
        foreach ($candidate in $windows) {
            if ($candidate.Current.Name -eq 'DeployR Market') { return $candidate }
        }
    }
    $errorText = if (Test-Path -LiteralPath $err) { Get-Content -LiteralPath $err -Raw } else { '' }
    throw "App window did not appear. $errorText"
}

function Open-Settings {
    param($Window)
    $tab = Find-Control $Window 'Name' 'Settings'
    $tab.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
}

function Set-Field {
    param($Window, [string]$Id, [string]$Value)
    $control = Find-Control $Window 'Id' $Id
    $control.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue($Value)
}

function Get-Field {
    param($Window, [string]$Id)
    $control = Find-Control $Window 'Id' $Id
    return $control.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).Current.Value
}

function Set-Checkbox {
    param($Window, [string]$Id, [bool]$Checked)
    $pattern = (Find-Control $Window 'Id' $Id).GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern)
    if (($pattern.Current.ToggleState -eq [System.Windows.Automation.ToggleState]::On) -ne $Checked) { $pattern.Toggle() }
}

function Invoke-DialogButton {
    param($Window, [string]$Title, [string]$Button)
    for ($i = 0; $i -lt 80; $i++) {
        $dialog = Find-Control $Window 'Name' $Title
        if ($null -ne $dialog) {
            $control = Find-Control $dialog 'Name' $Button
            if ($null -ne $control) {
                $control.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
                return
            }
        }
        Start-Sleep -Milliseconds 250
    }
    throw "Dialog '$Title' with button '$Button' was not shown."
}

function Start-TestImport {
    param($Window)
    (Find-Control $Window 'Name' 'Step Definitions').GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
    $grid = Find-Control $Window 'Id' 'CatalogGrid'
    $rowCondition = [System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::DataItem)
    $row = $grid.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $rowCondition)
    $row.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
    (Find-Control $Window 'Id' 'ImportButton').GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Invoke-DialogButton -Window $Window -Title 'Confirm import' -Button 'Yes'
}

function Wait-Activity {
    param($Window, [string]$Pattern)
    for ($i = 0; $i -lt 80; $i++) {
        $activity = Get-Field $Window 'ActivityBox'
        if ($activity -like $Pattern) { return }
        Start-Sleep -Milliseconds 250
    }
    throw "Activity did not match '$Pattern'. Last value: $activity"
}

function Wait-Status {
    param($Window, [string]$Pattern)
    for ($i = 0; $i -lt 80; $i++) {
        $status = Find-Control $Window 'Id' 'ConnectionStatus'
        if ($status.Current.Name -like $Pattern) { return }
        Start-Sleep -Milliseconds 250
    }
    throw "Connection status did not match '$Pattern'. Last value: $($status.Current.Name)"
}

function Close-TestWindow {
    param($Window)
    $Window.SetFocus()
    Start-Sleep -Milliseconds 500
    $Window.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).Close()
    if (-not $script:process.WaitForExit(10000)) {
        $textCondition = [System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
        $processCondition = [System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::ProcessIdProperty, $script:process.Id)
        $windows = [System.Windows.Automation.AutomationElement]::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children, $processCondition)
        $messages = foreach ($candidate in $windows) {
            $candidate.FindAll([System.Windows.Automation.TreeScope]::Descendants, $textCondition) | ForEach-Object { $_.Current.Name }
        }
        $errors = Get-Content -LiteralPath (Join-Path $root 'stderr.txt') -Raw
        throw "App did not close. $($messages -join ' ') $errors"
    }
    if ($script:process.ExitCode -ne 0) {
        throw "App exited with code $($script:process.ExitCode): $(Get-Content (Join-Path $root 'stderr.txt') -Raw)"
    }
    $script:process.Dispose()
    $script:process = $null
}

try {
    New-Item -ItemType Directory -Path $modulePath -Force | Out-Null
    "@{ ModuleVersion = '9.8.7'; RootModule = 'DeployR.Utility.psm1' }" | Set-Content (Join-Path $modulePath 'DeployR.Utility.psd1')
    @'
$script:authenticated = $false
function Connect-DeployR {
    [CmdletBinding()] param([string]$Url, [string]$Passcode)
    if ($Url -eq 'https://waiting.test:7281') {
        Start-Sleep -Seconds 120
        throw 'Simulated sign-in wait expired.'
    }
    if ($Url -ne 'https://example.test:7281' -or $Passcode -ne 'test-passcode-not-for-storage') {
        throw 'Connection rejected by fixture.'
    }
    Add-Content -LiteralPath $env:MARKET_UI_CONNECT_LOG -Value 'connect'
    $script:authenticated = $true
}
function Get-DeployRMetadata {
    [CmdletBinding()] param([string]$Type)
    if (-not $script:authenticated) { throw 'Module authentication was lost.' }
    if ($Type -eq 'ContentItem') { return }
    if ($Type -ne 'StepDefinition') { throw 'Incorrect metadata type.' }
    if (Test-Path -LiteralPath "$env:MARKET_UI_CONNECT_LOG.server-step") {
        Get-Content -LiteralPath "$env:MARKET_UI_CONNECT_LOG.server-step" -Raw | ConvertFrom-Json
    }
}
function Invoke-WebRequest {
    [CmdletBinding()] param([string]$Uri, $Headers, [string]$OutFile, [int]$TimeoutSec)
    if ($Uri -notlike '*/StepDefJSONs/ui-test.json') { throw 'Unexpected fixture download.' }
    Copy-Item -LiteralPath (Join-Path (Split-Path $env:MARKET_UI_CONNECT_LOG) 'step-definition.json') -Destination $OutFile
}
function Import-DeployRStepDefinition {
    [CmdletBinding()] param([string]$SourceFile, [switch]$Force)
    if (-not $script:authenticated -or $Force -or -not (Test-Path -LiteralPath $SourceFile)) { throw 'Invalid fixture import.' }
    $definition = Get-Content -LiteralPath $SourceFile -Raw | ConvertFrom-Json
    Add-Content -LiteralPath "$env:MARKET_UI_CONNECT_LOG.writes" -Value "create:$($definition.id)"
    if (Test-Path -LiteralPath "$env:MARKET_UI_CONNECT_LOG.allow-writes") { return }
    throw [Net.Http.HttpRequestException]::new('Fixture server denied this write.', $null, [Net.HttpStatusCode]::Forbidden)
}
function Set-DeployRMetadata {
    [CmdletBinding()] param([string]$Type, [object]$Object)
    if (-not $script:authenticated -or $Type -ne 'StepDefinition') { throw 'Invalid fixture update.' }
    Add-Content -LiteralPath "$env:MARKET_UI_CONNECT_LOG.writes" -Value "update:$($Object.id)"
}
'@ | Set-Content (Join-Path $modulePath 'DeployR.Utility.psm1')
    $definitionId = 'f773b057-22c4-4a8e-bbcc-a98919189b9e'
    @{ id = $definitionId; name = 'UI test definition' } | ConvertTo-Json | Set-Content (Join-Path $root 'step-definition.json')
    @{
        stepDefinitions = @(@{ id = $definitionId; name = 'UI test definition'; jsonFile = 'StepDefJSONs/ui-test.json'; referencedContentItems = @() })
    } | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $root 'DeployRMarket\StepDefinitions.json')
    $clientRoot = Split-Path (Split-Path $modulePath)
    Copy-Item -LiteralPath (Join-Path $PSHOME 'pwsh.exe') -Destination (Join-Path $clientRoot 'TwoPint.DeployR.ClientEngine.dll')
    . (Join-Path (Split-Path $PSScriptRoot) 'MarketClient.ps1')
    $expectedClient = Get-MarketClientInfo -ModulePath $modulePath

    # Change every persisted field without using the Save settings button.
    $window = Start-TestWindow
    Open-Settings $window
    Set-Field $window 'ServerBox' $server
    Set-Field $window 'DownloadBox' $downloads
    Set-Field $window 'ModuleBox' $modulePath
    Set-Field $window 'PasscodeBox' $passcode
    $moduleStatus = Find-Control $window 'Id' 'ModuleStatus'
    if ($moduleStatus.Current.Name -notlike "*available in ProgramData*Module: 9.8.7*Client: $($expectedClient.clientVersion)*") {
        throw "Module versions were not shown: $($moduleStatus.Current.Name)"
    }
    $connectButton = Find-Control $window 'Id' 'ConnectButton'
    $connectButton.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Wait-Status $window 'Connected to https://example.test:7281 (verified *)'
    $connectButton.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Wait-Status $window 'Connected to https://example.test:7281 (verified *)'
    if (@(Get-Content -LiteralPath $env:MARKET_UI_CONNECT_LOG).Count -ne 1) { throw 'Connect prompted for authentication again.' }

    Start-TestImport $window
    Wait-Status $window 'Connected to * | Import forbidden (403)'
    $okButton = $null
    for ($i = 0; $i -lt 20; $i++) {
        $okButton = Find-Control $window 'Name' 'OK'
        if ($null -ne $okButton) { break }
        Start-Sleep -Milliseconds 250
    }
    if ($null -eq $okButton) { throw 'The permission error dialog was not shown.' }
    $textCondition = [System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
    $permissionTexts = @($window.FindAll([System.Windows.Automation.TreeScope]::Descendants, $textCondition) | ForEach-Object { $_.Current.Name })
    if (@($permissionTexts | Where-Object { $_ -like '*403*DeployR permission*' }).Count -eq 0) { throw 'The permission error dialog omitted the actionable error.' }
    $okButton.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    if (@(Get-Content -LiteralPath $env:MARKET_UI_CONNECT_LOG).Count -ne 1) { throw 'A forbidden import triggered another sign-in.' }

    # Declining or cancelling conflicts must not call a write API.
    @{ id = $definitionId; name = 'UI test definition' } | ConvertTo-Json | Set-Content "$env:MARKET_UI_CONNECT_LOG.server-step"
    'allowed' | Set-Content "$env:MARKET_UI_CONNECT_LOG.allow-writes"
    $writesBefore = @(Get-Content "$env:MARKET_UI_CONNECT_LOG.writes").Count
    Start-TestImport $window
    Invoke-DialogButton -Window $window -Title 'Overwrite existing item?' -Button 'No'
    Wait-Activity $window '*Import complete.*skipped: 1*'
    Start-TestImport $window
    Invoke-DialogButton -Window $window -Title 'Overwrite existing item?' -Button 'Cancel'
    Wait-Activity $window '*Import cancelled before any server changes.*'
    if (@(Get-Content "$env:MARKET_UI_CONNECT_LOG.writes").Count -ne $writesBefore) { throw 'Declined or cancelled overwrite attempted a write.' }

    Open-Settings $window
    Set-Checkbox $window 'OverwriteBox' $true
    Start-TestImport $window
    Wait-Activity $window '*Import complete.*updated: 1*'
    if ((Get-Content "$env:MARKET_UI_CONNECT_LOG.writes" | Select-Object -Last 1) -ne "update:$definitionId") { throw 'Always-overwrite must directly update the existing GUID.' }
    $otherId = 'c0bfca9c-b7ca-440e-ad83-c9959455d94a'
    @{ id = $otherId; name = 'UI test definition' } | ConvertTo-Json | Set-Content "$env:MARKET_UI_CONNECT_LOG.server-step"
    $writesBefore = @(Get-Content "$env:MARKET_UI_CONNECT_LOG.writes").Count
    Start-TestImport $window
    Invoke-DialogButton -Window $window -Title 'Same name, different GUID' -Button 'No'
    Wait-Activity $window '*Import complete.*skipped: 1*'
    if (@(Get-Content "$env:MARKET_UI_CONNECT_LOG.writes").Count -ne $writesBefore) { throw 'A declined name-only conflict attempted a write.' }
    Start-TestImport $window
    Invoke-DialogButton -Window $window -Title 'Same name, different GUID' -Button 'Yes'
    Wait-Activity $window '*Import complete.*Created: 1*'
    if ((Get-Content "$env:MARKET_UI_CONNECT_LOG.writes" | Select-Object -Last 1) -ne "create:$definitionId") { throw 'A name-only collision remapped the incoming GUID.' }
    $disconnectButton = Find-Control $window 'Id' 'DisconnectButton'
    $disconnectButton.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Wait-Status $window 'Disconnected - select Connect*'
    $connectButton.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Wait-Status $window 'Connected to https://example.test:7281 (verified *)'
    if (@(Get-Content -LiteralPath $env:MARKET_UI_CONNECT_LOG).Count -ne 2) { throw 'Disconnect did not discard the authenticated session.' }
    Open-Settings $window

    Set-Field $window 'ServerBox' 'https://denied.test:7281'
    Wait-Status $window 'Not connected*'
    $connectButton.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Wait-Status $window 'Connection not verified*'
    $okButton = $null
    for ($i = 0; $i -lt 20; $i++) {
        $okButton = Find-Control $window 'Name' 'OK'
        if ($null -ne $okButton) { break }
        Start-Sleep -Milliseconds 250
    }
    if ($null -eq $okButton) { throw 'The connection error dialog was not shown.' }
    $okButton.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Set-Field $window 'ServerBox' $server
    Set-Field $window 'ModuleBox' (Join-Path $root 'missing-module')
    $moduleStatus = Find-Control $window 'Id' 'ModuleStatus'
    if ($moduleStatus.Current.Name -notlike 'DeployR module unavailable:*') { throw 'A missing module was reported as available.' }
    Set-Field $window 'ModuleBox' $modulePath
    $themeBox = Find-Control $window 'Id' 'ThemeBox'
    $themeBox.GetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    Start-Sleep -Milliseconds 500
    $darkCondition = [System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::NameProperty, 'Dark')
    $darkOptions = $window.FindAll([System.Windows.Automation.TreeScope]::Descendants, $darkCondition)
    $selected = $false
    foreach ($option in $darkOptions) {
        $pattern = $null
        if ($option.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$pattern)) {
            $pattern.Select()
            $selected = $true
            break
        }
    }
    if (-not $selected) { throw 'Dark theme option was not found.' }
    $themeBox.GetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern).Collapse()
    Close-TestWindow $window

    $settingsFile = Join-Path $root 'DeployRMarket\settings.json'
    $settingsText = Get-Content -LiteralPath $settingsFile -Raw
    $settings = $settingsText | ConvertFrom-Json
    if ($settings.server -ne $server -or $settings.downloadPath -ne $downloads -or
        $settings.modulePath -ne $modulePath -or $settings.theme -ne 'Dark' -or $settings.alwaysOverwrite -ne $true) {
        throw 'Settings were not saved on close.'
    }
    if ($settingsText.Contains($passcode) -or $settings.PSObject.Properties.Name -contains 'passcode' -or
        $settings.savePasscode -ne $false -or $settings.protectedPasscode) {
        throw 'The passcode was saved without opt-in.'
    }

    # Verify a new app process actually loads the settings from ProgramData.
    $window = Start-TestWindow
    Open-Settings $window
    Wait-Status $window 'Not connected*'
    $moduleStatus = Find-Control $window 'Id' 'ModuleStatus'
    if ($moduleStatus.Current.Name -notlike "*available in ProgramData*Module: 9.8.7*Client: $($expectedClient.clientVersion)*") {
        throw 'Module availability and versions were not restored.'
    }
    if ((Get-Field $window 'ServerBox') -ne $server -or (Get-Field $window 'DownloadBox') -ne $downloads -or
        (Get-Field $window 'ModuleBox') -ne $modulePath) {
        throw 'Saved settings were not restored.'
    }
    $themeBox = Find-Control $window 'Id' 'ThemeBox'
    $selection = $themeBox.GetCurrentPattern([System.Windows.Automation.SelectionPattern]::Pattern).Current.GetSelection()
    if ($selection.Count -ne 1 -or $selection[0].Current.Name -ne 'Dark') { throw 'The theme was not restored.' }
    $overwritePattern = (Find-Control $window 'Id' 'OverwriteBox').GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern)
    if ($overwritePattern.Current.ToggleState -ne [System.Windows.Automation.ToggleState]::On) { throw 'Always-overwrite was not restored.' }

    Set-Field $window 'ServerBox' 'https://waiting.test:7281'
    $connectButton = Find-Control $window 'Id' 'ConnectButton'
    $connectButton.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Wait-Status $window 'Checking server access:*'
    $cancelButton = Find-Control $window 'Id' 'CancelButton'
    $cancelButton.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    $yesButton = $null
    for ($i = 0; $i -lt 20; $i++) {
        $yesButton = Find-Control $window 'Name' 'Yes'
        if ($null -ne $yesButton) { break }
        Start-Sleep -Milliseconds 250
    }
    if ($null -eq $yesButton) { throw 'Cancellation confirmation was not shown.' }
    $yesButton.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Wait-Status $window 'Not connected - operation cancelled'
    Set-Field $window 'ServerBox' $server
    Set-Field $window 'PasscodeBox' $passcode
    $connectButton.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Wait-Status $window 'Connected to https://example.test:7281 (verified *)'
    Set-Checkbox $window 'SavePasscodeBox' $true

    # A failed save must let the user keep the window open and correct the value.
    Set-Field $window 'DownloadBox' 'relative-path'
    $window.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).Close()
    $noButton = $null
    for ($i = 0; $i -lt 20; $i++) {
        Start-Sleep -Milliseconds 250
        $noButton = Find-Control $window 'Name' 'No'
        if ($null -ne $noButton) { break }
    }
    if ($null -eq $noButton) { throw 'The save failure confirmation did not appear.' }
    $noButton.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    $process.Refresh()
    if ($process.HasExited) { throw 'The app closed despite choosing to keep it open.' }
    Set-Field $window 'DownloadBox' $downloads
    Close-TestWindow $window

    $settingsText = Get-Content -LiteralPath $settingsFile -Raw
    $settings = $settingsText | ConvertFrom-Json
    if ($settingsText.Contains($passcode) -or $settings.savePasscode -ne $true -or -not $settings.protectedPasscode) {
        throw 'Opt-in did not save an encrypted passcode.'
    }
    $requestFiles = Get-ChildItem -LiteralPath (Join-Path $root 'DeployRMarket\Runs') -File -Recurse
    foreach ($file in $requestFiles) {
        if ((Get-Content -LiteralPath $file.FullName -Raw).Contains($passcode)) { throw 'A passcode leaked into an operation file.' }
    }
    $window = Start-TestWindow
    Open-Settings $window
    # Successful authentication without re-entering the passcode proves startup decryption.
    $connectButton = Find-Control $window 'Id' 'ConnectButton'
    $connectButton.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Wait-Status $window 'Connected to https://example.test:7281 (verified *)'
    Set-Checkbox $window 'SavePasscodeBox' $false
    (Find-Control $window 'Id' 'SaveButton').GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    for ($i = 0; $i -lt 40; $i++) {
        Start-Sleep -Milliseconds 100
        $settings = Get-Content -LiteralPath $settingsFile -Raw | ConvertFrom-Json
        if ($settings.savePasscode -eq $false -and -not $settings.protectedPasscode) { break }
    }
    if ($settings.savePasscode -ne $false -or $settings.protectedPasscode) { throw 'Unchecking save-passcode did not remove the encrypted value.' }
    Set-Field $window 'ServerBox' 'https://waiting.test:7281'
    $connectButton = Find-Control $window 'Id' 'ConnectButton'
    $connectButton.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Wait-Status $window 'Checking server access:*'
    $window.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).Close()
    $yesButton = $null
    for ($i = 0; $i -lt 20; $i++) {
        $yesButton = Find-Control $window 'Name' 'Yes'
        if ($null -ne $yesButton) { break }
        Start-Sleep -Milliseconds 250
    }
    if ($null -eq $yesButton) { throw 'Closing during sign-in did not offer to cancel.' }
    $yesButton.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    if (-not $process.WaitForExit(10000) -or $process.ExitCode -ne 0) { throw 'The app could not close during a pending sign-in.' }
    $process.Dispose()
    $process = $null
    Write-Host 'PASS: settings and overwrite preference save on close and restore on next launch'
    Write-Host 'PASS: passcodes are not saved by default; opt-in encrypts and restores them; opt-out removes the saved value'
    Write-Host 'PASS: overwrite decline/cancel makes no writes; always-overwrite still prompts for name-only collisions'
    Write-Host 'PASS: invalid settings can be corrected instead of closing without saving'
    Write-Host 'PASS: connection verification, failure, invalidation, and local module/client version display'
    Write-Host 'PASS: sign-in reuse, cancelling sign-in, reconnecting after cancellation, and closing during sign-in'
    Write-Host 'PASS: forbidden imports stay connected and Disconnect permits a new sign-in'
}
catch {
    Write-Host "FAIL: $($_.Exception.Message)"
    throw
}
finally {
    if ($null -ne $process) {
        $process.Refresh()
        if (-not $process.HasExited) {
            Stop-Process -Id $process.Id -Force
            $null = $process.WaitForExit(10000)
        }
        $process.Dispose()
    }
    $env:ProgramData = $originalProgramData
    $env:MARKET_UI_CONNECT_LOG = $originalConnectLog
    Start-Sleep -Milliseconds 500
    Remove-Item -LiteralPath $root -Recurse -Force
}
