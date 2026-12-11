#Requires -Version 7.0

<#
.SYNOPSIS
    Opens the DeployR Market Windows application.
.DESCRIPTION
    Browses the DeployRMarket step-definition catalog and imports selected items
    and their referenced content into a local or remote DeployR server. Settings,
    operation logs, client downloads, and the default content downloads are stored
    under ProgramData\DeployRMarket. Requires Windows and PowerShell 7. Automatic
    client extraction requires administrator rights. Imports can update items.
.EXAMPLE
    pwsh -NoProfile -STA -File .\MarketApp.ps1
.NOTES
    Author: Copilot
    Created: 2026-12-10
    Change History:
    2026-12-10 - Initial Windows market browser and importer.
    2026-12-10 - Save settings automatically when the app closes.
    2026-12-10 - Show connection verification and local client/module versions.
    2026-12-11 - Retain authenticated worker sessions and allow cancellation during sign-in.
    2026-12-11 - Report import permissions separately from connection status.
    2026-12-11 - Review GUID/name conflicts and optionally save a Windows-encrypted passcode.
#>

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName System.Windows.Forms
. (Join-Path $PSScriptRoot 'MarketClient.ps1')

$dataRoot = Join-Path $env:ProgramData 'DeployRMarket'
$settingsPath = Join-Path $dataRoot 'settings.json'
$catalogPath = Join-Path $dataRoot 'StepDefinitions.json'
$workerPath = Join-Path $PSScriptRoot 'MarketWorker.ps1'
$defaultModule = Join-Path $env:ProgramFiles '2Pint Software\DeployR\Client\PSModules\DeployR.Utility'
New-Item -ItemType Directory -Path $dataRoot -Force | Out-Null
$settings = [ordered]@{
    server = ''
    downloadPath = (Join-Path $dataRoot 'Downloads')
    modulePath = $defaultModule
    theme = 'System'
    alwaysOverwrite = $false
    savePasscode = $false
    protectedPasscode = ''
}
if (Test-Path -LiteralPath $settingsPath) {
    try {
        $saved = Get-Content -LiteralPath $settingsPath -Raw | ConvertFrom-Json
        foreach ($key in @($settings.Keys)) {
            if ($null -ne $saved.$key) {
                if ($settings[$key] -is [bool]) {
                    if ($saved.$key -isnot [bool]) { throw "Setting '$key' must be true or false." }
                    $settings[$key] = $saved.$key
                }
                else { $settings[$key] = [string]$saved.$key }
            }
        }
    }
    catch {
        [System.Windows.MessageBox]::Show("Unable to read settings: $($_.Exception.Message)", 'DeployR Market') | Out-Null
        return
    }
}

[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="DeployR Market" Height="720" Width="1050" MinHeight="600" MinWidth="800" WindowStartupLocation="CenterScreen">
    <Window.Resources>
        <SolidColorBrush x:Key="Surface" Color="#FFFFFFFF"/>
        <SolidColorBrush x:Key="Text" Color="#FF1E293B"/>
        <SolidColorBrush x:Key="Field" Color="#FFF1F5F9"/>
        <Style TargetType="TextBlock"><Setter Property="Foreground" Value="{DynamicResource Text}"/></Style>
        <Style TargetType="TextBox"><Setter Property="Background" Value="{DynamicResource Field}"/><Setter Property="Foreground" Value="{DynamicResource Text}"/><Setter Property="Padding" Value="6"/><Setter Property="BorderBrush" Value="#FF94A3B8"/></Style>
        <Style TargetType="PasswordBox"><Setter Property="Background" Value="{DynamicResource Field}"/><Setter Property="Foreground" Value="{DynamicResource Text}"/><Setter Property="Padding" Value="6"/></Style>
        <Style TargetType="CheckBox"><Setter Property="Foreground" Value="{DynamicResource Text}"/></Style>
        <Style TargetType="Button"><Setter Property="Margin" Value="0,0,8,0"/><Setter Property="Padding" Value="14,7"/><Setter Property="MinWidth" Value="90"/></Style>
    </Window.Resources>
    <Grid Background="{DynamicResource Surface}" Margin="18">
        <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/><RowDefinition Height="150"/></Grid.RowDefinitions>
        <StackPanel Grid.Row="0" Margin="0,0,0,12">
            <TextBlock Text="DeployR Market" FontSize="26" FontWeight="SemiBold"/>
            <TextBlock Text="Browse and import community content into DeployR" Margin="0,2,0,0"/>
            <Grid Margin="0,10,0,0">
                <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                <Ellipse x:Name="ConnectionIcon" Width="12" Height="12" Fill="#FF94A3B8" Margin="0,0,8,0"/>
                <TextBlock x:Name="ConnectionStatus" Grid.Column="1" Text="Not connected" VerticalAlignment="Center" TextWrapping="Wrap"
                           ToolTip="Shows the last successful connection check, not a continuously monitored session."/>
                <StackPanel Grid.Column="2" Orientation="Horizontal">
                    <Button x:Name="ConnectButton" Content="Connect" Margin="12,0,0,0"/>
                    <Button x:Name="DisconnectButton" Content="Disconnect" IsEnabled="False" Margin="8,0,0,0"/>
                    <Button x:Name="CancelButton" Content="Cancel operation" IsEnabled="False" Margin="8,0,0,0"/>
                </StackPanel>
            </Grid>
            <TextBlock x:Name="ModuleStatus" TextWrapping="Wrap" Margin="0,8,0,0" FontSize="12"/>
        </StackPanel>
        <TabControl x:Name="Tabs" Grid.Row="1">
            <TabItem Header="Step Definitions">
                <Grid Margin="12" Background="{DynamicResource Surface}">
                    <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
                    <DockPanel Margin="0,0,0,10">
                        <TextBlock Text="Search" VerticalAlignment="Center" Margin="0,0,8,0"/>
                        <TextBox x:Name="SearchBox" MinWidth="220"/>
                    </DockPanel>
                    <DataGrid x:Name="CatalogGrid" Grid.Row="1" AutoGenerateColumns="False" IsReadOnly="True" SelectionMode="Extended" SelectionUnit="FullRow" CanUserAddRows="False" Background="{DynamicResource Field}" Foreground="{DynamicResource Text}" RowBackground="{DynamicResource Field}" AlternatingRowBackground="{DynamicResource Surface}" GridLinesVisibility="Horizontal" HeadersVisibility="Column">
                        <DataGrid.Columns>
                            <DataGridTextColumn Header="Name" Binding="{Binding name}" Width="*"/>
                            <DataGridTextColumn Header="Referenced content" Binding="{Binding contentNames}" Width="2*"/>
                        </DataGrid.Columns>
                    </DataGrid>
                    <StackPanel Grid.Row="2" Orientation="Horizontal" Margin="0,10,0,0">
                        <Button x:Name="RefreshButton" Content="Refresh catalog"/>
                        <Button x:Name="ImportButton" Content="Import selected"/>
                        <TextBlock Text="Use Ctrl or Shift to select multiple items." VerticalAlignment="Center"/>
                    </StackPanel>
                </Grid>
            </TabItem>
            <TabItem Header="Applications"><TextBlock Text="Coming soon" FontSize="20" Margin="20"/></TabItem>
            <TabItem Header="Scripts"><TextBlock Text="Coming soon" FontSize="20" Margin="20"/></TabItem>
            <TabItem Header="Task Sequences"><TextBlock Text="Coming soon" FontSize="20" Margin="20"/></TabItem>
            <TabItem Header="Settings">
                <ScrollViewer VerticalScrollBarVisibility="Auto">
                    <StackPanel Background="{DynamicResource Surface}" Margin="16">
                        <TextBlock Text="DeployR server URL (HTTPS)" FontWeight="SemiBold"/>
                        <TextBox x:Name="ServerBox" Margin="0,4,0,12" ToolTip="Example: https://deployr.example.com:7281"/>
                        <TextBlock Text="Download folder" FontWeight="SemiBold"/>
                        <DockPanel Margin="0,4,0,12"><Button x:Name="BrowseButton" DockPanel.Dock="Right" Content="Browse..."/><TextBox x:Name="DownloadBox"/></DockPanel>
                        <TextBlock Text="DeployR.Utility module path" FontWeight="SemiBold"/>
                        <TextBox x:Name="ModuleBox" Margin="0,4,0,12"/>
                        <TextBlock Text="Theme" FontWeight="SemiBold"/>
                        <ComboBox x:Name="ThemeBox" Width="180" HorizontalAlignment="Left" Margin="0,4,0,12">
                            <ComboBoxItem Content="System"/><ComboBoxItem Content="Light"/><ComboBoxItem Content="Dark"/>
                        </ComboBox>
                        <CheckBox x:Name="OverwriteBox" Content="Always overwrite existing items" Margin="0,0,0,12"
                                  ToolTip="Applies only to matching GUIDs. Different GUIDs with the same name always require confirmation."/>
                        <StackPanel Orientation="Horizontal">
                            <TextBlock Text="Passcode (optional)" FontWeight="SemiBold" VerticalAlignment="Center"/>
                            <CheckBox x:Name="SavePasscodeBox" Content="Save passcode to settings file" Margin="16,0,0,0"
                                      ToolTip="Encrypted with Windows DPAPI for this Windows user on this computer. Not portable to another user or computer."/>
                        </StackPanel>
                        <PasswordBox x:Name="PasscodeBox" Margin="0,4,0,5"/>
                        <TextBlock Text="When blank, DeployR.Utility uses its normal authentication flow." TextWrapping="Wrap" Margin="0,0,0,12"/>
                        <StackPanel Orientation="Horizontal">
                            <Button x:Name="SaveButton" Content="Save settings"/>
                            <Button x:Name="SetupButton" Content="Download client"/>
                        </StackPanel>
                        <TextBlock Text="Settings are also saved when you close the app." TextWrapping="Wrap" Margin="0,10,0,0"/>
                        <TextBlock Text="Client download requires administrator rights and can be large. The server certificate must be trusted." TextWrapping="Wrap" Margin="0,10,0,0"/>
                    </StackPanel>
                </ScrollViewer>
            </TabItem>
        </TabControl>
        <TextBlock Grid.Row="2" Text="Activity" FontWeight="SemiBold" Margin="0,10,0,5"/>
        <TextBox x:Name="ActivityBox" Grid.Row="3" IsReadOnly="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" AcceptsReturn="True" FontFamily="Consolas"/>
    </Grid>
</Window>
'@
$reader = [System.Xml.XmlNodeReader]::new($xaml)
$window = [Windows.Markup.XamlReader]::Load($reader)
foreach ($name in @('Tabs', 'SearchBox', 'CatalogGrid', 'RefreshButton', 'ImportButton', 'ServerBox', 'DownloadBox', 'ModuleBox', 'ThemeBox', 'PasscodeBox', 'SavePasscodeBox', 'OverwriteBox', 'SaveButton', 'SetupButton', 'BrowseButton', 'ActivityBox', 'ConnectButton', 'ConnectionIcon', 'ConnectionStatus', 'ModuleStatus', 'CancelButton', 'DisconnectButton')) {
    Set-Variable -Name $name -Value $window.FindName($name)
}
$ServerBox.Text = $settings.server
$DownloadBox.Text = $settings.downloadPath
$ModuleBox.Text = $settings.modulePath
$ThemeBox.SelectedIndex = switch ($settings.theme) { 'Light' { 1 } 'Dark' { 2 } default { 0 } }
$OverwriteBox.IsChecked = $settings.alwaysOverwrite
$SavePasscodeBox.IsChecked = $settings.savePasscode
if ($settings.savePasscode -and $settings.protectedPasscode) {
    try {
        $securePasscode = ConvertTo-SecureString -String $settings.protectedPasscode -ErrorAction Stop
        try { $PasscodeBox.Password = [Net.NetworkCredential]::new('', $securePasscode).Password }
        finally { $securePasscode.Dispose() }
    }
    catch {
        [System.Windows.MessageBox]::Show($window, 'Unable to decrypt the saved passcode for this Windows user and computer. Re-enter it in Settings.', 'DeployR Market', 'OK', 'Warning') | Out-Null
    }
}
$script:manifest = $null
$script:process = $null
$script:operation = $null
$script:runDirectory = $null
$script:busy = $false
$script:resetConnection = $false
$script:connected = $false

function Show-Error {
    param([string]$Message)
    [System.Windows.MessageBox]::Show($window, $Message, 'DeployR Market', 'OK', 'Error') | Out-Null
}

function Set-Theme {
    $theme = ([System.Windows.Controls.ComboBoxItem]$ThemeBox.SelectedItem).Content
    $dark = $theme -eq 'Dark'
    if ($theme -eq 'System') {
        $personalize = Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -ErrorAction SilentlyContinue
        $dark = $null -ne $personalize -and $personalize.AppsUseLightTheme -eq 0
    }
    $colors = if ($dark) { @('#FF151C28', '#FFE5E7EB', '#FF263244') } else { @('#FFFFFFFF', '#FF1E293B', '#FFF1F5F9') }
    $window.Resources['Surface'] = [Windows.Media.SolidColorBrush]::new([Windows.Media.ColorConverter]::ConvertFromString($colors[0]))
    $window.Resources['Text'] = [Windows.Media.SolidColorBrush]::new([Windows.Media.ColorConverter]::ConvertFromString($colors[1]))
    $window.Resources['Field'] = [Windows.Media.SolidColorBrush]::new([Windows.Media.ColorConverter]::ConvertFromString($colors[2]))
}

function Save-Settings {
    $settings.server = $ServerBox.Text.Trim()
    $settings.downloadPath = $DownloadBox.Text.Trim()
    $settings.modulePath = $ModuleBox.Text.Trim()
    $settings.theme = [string]([System.Windows.Controls.ComboBoxItem]$ThemeBox.SelectedItem).Content
    $settings.alwaysOverwrite = [bool]$OverwriteBox.IsChecked
    $settings.savePasscode = [bool]$SavePasscodeBox.IsChecked
    $settings.protectedPasscode = ''
    if ($settings.savePasscode -and $PasscodeBox.Password.Length -gt 0) {
        $securePasscode = ConvertTo-SecureString -String $PasscodeBox.Password -AsPlainText -Force
        try { $settings.protectedPasscode = ConvertFrom-SecureString -SecureString $securePasscode -ErrorAction Stop }
        finally { $securePasscode.Dispose() }
    }
    if ([string]::IsNullOrWhiteSpace($settings.downloadPath) -or -not [IO.Path]::IsPathFullyQualified($settings.downloadPath)) {
        throw 'Download folder must be an absolute path.'
    }
    if ([string]::IsNullOrWhiteSpace($settings.modulePath)) { throw 'Enter the DeployR.Utility module path.' }
    $settings | ConvertTo-Json | Set-Content -LiteralPath $settingsPath -Encoding utf8
}

function Set-ConnectionStatus {
    param(
        [ValidateSet('Disconnected', 'Connecting', 'Connected', 'Failed')]
        [string]$State,
        [string]$Message
    )
    $color = switch ($State) {
        'Connected' { '#FF22C55E' }
        'Connecting' { '#FFF59E0B' }
        'Failed' { '#FFEF4444' }
        default { '#FF94A3B8' }
    }
    $ConnectionIcon.Fill = [Windows.Media.SolidColorBrush]::new([Windows.Media.ColorConverter]::ConvertFromString($color))
    $ConnectionStatus.Text = $Message
    $script:connected = $State -eq 'Connected'
    $DisconnectButton.IsEnabled = $script:connected -and -not $script:busy
}

function Update-ModuleStatus {
    try {
        $info = Get-MarketClientInfo -ModulePath $ModuleBox.Text.Trim()
        $moduleVersion = if ($info.moduleVersion) { $info.moduleVersion } else { 'unknown (no manifest)' }
        $clientVersion = if ($info.clientVersion) { $info.clientVersion } else { 'unknown (client assembly not found)' }
        $programDataPrefix = [IO.Path]::GetFullPath($dataRoot).TrimEnd('\') + '\'
        $location = if ($info.modulePath.StartsWith($programDataPrefix, [StringComparison]::OrdinalIgnoreCase)) { 'ProgramData' } else { 'external path' }
        $ModuleStatus.Text = "DeployR.Utility available in $location | Module: $moduleVersion | Client: $clientVersion"
        $ModuleStatus.ToolTip = $info.modulePath
    }
    catch {
        $ModuleStatus.Text = "DeployR module unavailable: $($_.Exception.Message)"
        $ModuleStatus.ToolTip = $ModuleBox.Text
    }
}

function Set-OperationControls {
    param([bool]$Enabled)
    foreach ($control in @($RefreshButton, $ImportButton, $SetupButton, $ConnectButton, $ServerBox, $ModuleBox, $PasscodeBox, $OverwriteBox)) {
        $control.IsEnabled = $Enabled
    }
    $CancelButton.IsEnabled = -not $Enabled
    $DisconnectButton.IsEnabled = $Enabled -and $script:connected
}

function Update-Catalog {
    if ($null -eq $script:manifest) { return }
    $search = $SearchBox.Text.Trim()
    $items = foreach ($definition in @($script:manifest.stepDefinitions)) {
        $names = @($definition.referencedContentItems | Where-Object { $_ } | ForEach-Object { [string]$_.name } | Sort-Object -Unique) -join ', '
        if (-not $search -or [string]$definition.name -like "*$search*" -or $names -like "*$search*") {
            [pscustomobject]@{ name = [string]$definition.name; id = [string]$definition.id; contentNames = $names }
        }
    }
    $CatalogGrid.ItemsSource = @($items | Sort-Object name)
}

function Load-Catalog {
    param([string]$Path)
    $manifest = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    if (-not $manifest.stepDefinitions) { throw 'The saved market catalog is empty or invalid.' }
    $script:manifest = $manifest
    Update-Catalog
}

function Confirm-ImportPlan {
    param([object]$Plan)
    $decisions = [Collections.Generic.List[object]]::new()
    foreach ($item in $Plan.items) {
        $action = $item.action
        $skippedContent = @($decisions | Where-Object { $_.action -eq 'Skip' } | ForEach-Object { $_.key })
        if (@($item.references | Where-Object { "ContentItem/$_" -in $skippedContent }).Count -gt 0) {
            $action = 'Skip'
        }
        if ($action -eq 'Update' -and -not $settings.alwaysOverwrite) {
            $message = "$($item.type): $($item.name)`nGUID: $($item.id)`nExisting server name: $($item.existingName)`n`nOverwrite this matching GUID?`nYes = overwrite; No = skip; Cancel = cancel the entire import before any changes.`nSkipping content also skips steps that require it."
            $answer = [System.Windows.MessageBox]::Show($window, $message, 'Overwrite existing item?', 'YesNoCancel', 'Warning', 'No')
            if ($answer -eq 'Cancel') { return $null }
            if ($answer -eq 'No') { $action = 'Skip' }
        }
        if ($action -notin @('Reuse', 'Skip') -and $item.nameMatches.Count -gt 0) {
            $matches = @($item.nameMatches | ForEach-Object { "$($_.name) [$($_.id)]" }) -join "`n"
            $message = "$($item.type): $($item.name)`nIncoming GUID: $($item.id)`n`nThe same name exists with different GUID(s):`n$matches`n`nContinue using the incoming GUID? Name-only matches will NOT be overwritten or remapped. This can leave duplicate names.`nYes = continue; No = skip; Cancel = cancel the entire import before any changes."
            $answer = [System.Windows.MessageBox]::Show($window, $message, 'Same name, different GUID', 'YesNoCancel', 'Warning', 'No')
            if ($answer -eq 'Cancel') { return $null }
            if ($answer -eq 'No') { $action = 'Skip' }
        }
        $decisions.Add(@{ key = $item.key; action = $action; approvedNameIds = @($item.nameMatches.id) })
    }
    return ,$decisions.ToArray()
}

# Keep the same worker alive so DeployR.Utility retains its authentication tokens.
function Start-Worker {
    if ($null -ne $script:process) {
        if (-not $script:process.HasExited) { return }
        $script:process.Dispose()
        $script:process = $null
    }
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = Join-Path $PSHOME 'pwsh.exe'
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    foreach ($argument in @('-NoLogo', '-NoProfile', '-NonInteractive', '-File', $workerPath, '-Action', 'Session', '-WorkDirectory', $dataRoot)) {
        $info.ArgumentList.Add($argument)
    }
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $info
    if (-not $process.Start()) { throw 'Could not start the market worker.' }
    $script:stdoutTask = $process.StandardOutput.ReadLineAsync()
    $script:stderrTask = $process.StandardError.ReadLineAsync()
    $script:process = $process
}

function Stop-Worker {
    $timer.Stop()
    if ($null -ne $script:process) {
        if (-not $script:process.HasExited) {
            # Only terminate this app's worker, never the browser or other PowerShell sessions.
            Stop-Process -Id $script:process.Id -Force -ErrorAction Stop
            $script:process.WaitForExit()
        }
        $script:process.Dispose()
        $script:process = $null
    }
    $script:busy = $false
    $script:resetConnection = $true
    Set-OperationControls $true
}

function Start-Operation {
    param([string]$Action, [hashtable]$Request, [string]$Passcode = '')
    if ($script:busy) { throw 'Wait for the current operation to finish or cancel it.' }
    $run = Join-Path $dataRoot ("Runs\{0}-{1}" -f (Get-Date -Format 'yyyyMMdd-HHmmss'), [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $run -Force | Out-Null
    $Request | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath (Join-Path $run 'request.json') -Encoding utf8
    Start-Worker
    $command = @{ action = $Action; workDirectory = $run; passcode = $Passcode; resetConnection = $script:resetConnection }
    $script:process.StandardInput.WriteLine(($command | ConvertTo-Json -Compress))
    $script:process.StandardInput.Flush()
    $script:resetConnection = $false
    $script:workerOutput = ''
    $script:busy = $true
    $script:operation = $Action
    $script:runDirectory = $run
    Set-OperationControls $false
    if ($Action -in @('Connect', 'Preflight', 'Import')) {
        Set-ConnectionStatus -State Connecting -Message "Checking server access: $($Request.server)..."
    }
    $ActivityBox.Text = "Starting $Action...`r`n"
    $timer.Start()
}

function Read-WorkerOutput {
    foreach ($streamName in @('stdout', 'stderr')) {
        $taskName = "${streamName}Task"
        $task = Get-Variable -Name $taskName -Scope Script -ValueOnly
        while ($null -ne $task -and $task.IsCompleted) {
            $line = $task.GetAwaiter().GetResult()
            if ($null -eq $line) {
                $task = $null
            }
            else {
                $script:workerOutput += "$line`r`n"
                if ($streamName -eq 'stdout') {
                    $task = $script:process.StandardOutput.ReadLineAsync()
                }
                else {
                    $task = $script:process.StandardError.ReadLineAsync()
                }
            }
        }
        Set-Variable -Name $taskName -Scope Script -Value $task
    }
}

$timer = [Windows.Threading.DispatcherTimer]::new()
$timer.Interval = [TimeSpan]::FromMilliseconds(500)
$timer.Add_Tick({
    try {
        Read-WorkerOutput
        $log = Join-Path $script:runDirectory 'activity.log'
        if (Test-Path -LiteralPath $log) {
            $ActivityBox.Text = (Get-Content -LiteralPath $log -Raw) + "`r`n" + $script:workerOutput
            $ActivityBox.ScrollToEnd()
        }
        $completionPath = Join-Path $script:runDirectory 'completion.json'
        if (-not (Test-Path -LiteralPath $completionPath)) {
            if ($script:process.HasExited) { throw 'The background worker exited unexpectedly. Review Activity and select Connect to try again.' }
            return
        }
        $timer.Stop()
        $completion = Get-Content -LiteralPath $completionPath -Raw | ConvertFrom-Json
        Read-WorkerOutput
        $ActivityBox.Text = (Get-Content -LiteralPath $log -Raw -ErrorAction SilentlyContinue) + "`r`n" + $script:workerOutput
        $script:busy = $false
        Set-OperationControls $true
        if (-not $completion.success) {
            if ($script:operation -in @('Connect', 'Preflight', 'Import')) {
                if ($null -ne $completion.connection) {
                    $checkedAt = [DateTimeOffset]::Parse($completion.connection.checkedAt).ToLocalTime().ToString('HH:mm:ss')
                    $suffix = if ($completion.errorKind -eq 'ImportForbidden') { 'Import forbidden (403)' } else { 'Operation failed (see Activity)' }
                    Set-ConnectionStatus -State Connected -Message "Connected to $($completion.connection.server) (verified $checkedAt) | $suffix"
                }
                else {
                    Set-ConnectionStatus -State Failed -Message 'Connection not verified - operation failed (see Activity)'
                }
            }
            Show-Error "$($completion.errorMessage)`n`nReview Activity and the log in $script:runDirectory."
            return
        }
        $result = Join-Path $script:runDirectory 'result.json'
        if ($script:operation -eq 'Refresh') {
            Load-Catalog $result
            Copy-Item -LiteralPath $result -Destination $catalogPath -Force
        }
        elseif ($script:operation -eq 'SetupClient') {
            $clientResult = Get-Content -LiteralPath $result -Raw | ConvertFrom-Json
            $ModuleBox.Text = [string]$clientResult.modulePath
            Update-ModuleStatus
            Save-Settings
        }
        elseif ($script:operation -in @('Connect', 'Preflight', 'Import')) {
            $connectionResult = Get-Content -LiteralPath $result -Raw | ConvertFrom-Json
            $checkedAt = [DateTimeOffset]::Parse($connectionResult.checkedAt).ToLocalTime().ToString('HH:mm:ss')
            Set-ConnectionStatus -State Connected -Message "Connected to $($connectionResult.server) (verified $checkedAt)"
            Update-ModuleStatus
            if ($script:operation -eq 'Preflight') {
                $decisions = Confirm-ImportPlan -Plan $connectionResult
                if ($null -eq $decisions) {
                    $ActivityBox.AppendText("`r`nImport cancelled before any server changes.")
                    return
                }
                Start-Operation -Action Import -Request @{
                    server = $settings.server; modulePath = $settings.modulePath
                    planId = $connectionResult.planId; decisions = $decisions
                    alwaysOverwrite = $settings.alwaysOverwrite
                }
            }
        }
    }
    catch {
        Stop-Worker
        if ($script:operation -in @('Connect', 'Preflight', 'Import')) {
            Set-ConnectionStatus -State Failed -Message 'Connection not verified - operation failed (see Activity)'
        }
        Show-Error $_.Exception.Message
    }
})

$RefreshButton.Add_Click({ try { Start-Operation -Action Refresh -Request @{} } catch { Show-Error $_.Exception.Message } })
$ConnectButton.Add_Click({
    try {
        Save-Settings
        Start-Operation -Action Connect -Request @{ server = $settings.server; modulePath = $settings.modulePath } -Passcode $PasscodeBox.Password
    }
    catch {
        Set-ConnectionStatus -State Failed -Message 'Connection not verified - check Settings'
        Show-Error $_.Exception.Message
    }
})
$DisconnectButton.Add_Click({
    try {
        Stop-Worker
        Set-ConnectionStatus -State Disconnected -Message 'Disconnected - select Connect to sign in again'
        $ActivityBox.AppendText("`r`nDisconnected. Select Connect to sign in with the required DeployR permissions.")
    }
    catch { Show-Error $_.Exception.Message }
})
$CancelButton.Add_Click({
    $answer = [System.Windows.MessageBox]::Show($window, 'Cancel the current operation? Any server items already imported will remain. The connection will be discarded.', 'Cancel operation', 'YesNo', 'Warning')
    if ($answer -ne 'Yes') { return }
    try {
        Stop-Worker
        $message = 'Operation cancelled. Select Connect to sign in again.'
        $ActivityBox.AppendText("`r`n$message")
        Add-Content -LiteralPath (Join-Path $script:runDirectory 'activity.log') -Value $message -Encoding utf8
        Set-ConnectionStatus -State Disconnected -Message 'Not connected - operation cancelled'
    }
    catch { Show-Error $_.Exception.Message }
})
$ImportButton.Add_Click({
    try {
        $ids = @($CatalogGrid.SelectedItems | ForEach-Object { $_.id })
        if ($ids.Count -eq 0) { throw 'Select one or more step definitions.' }
        if (-not (Test-Path -LiteralPath $catalogPath)) { throw 'Refresh the catalog before importing.' }
        Save-Settings
        $answer = [System.Windows.MessageBox]::Show($window, "Scan and import $($ids.Count) selected item(s) and their referenced content into $($settings.server)? Conflicts will be reviewed before any changes.", 'Confirm import', 'YesNo', 'Warning')
        if ($answer -ne 'Yes') { return }
        $request = @{ server = $settings.server; downloadPath = $settings.downloadPath; modulePath = $settings.modulePath; ids = $ids; manifestPath = $catalogPath }
        Start-Operation -Action Preflight -Request $request -Passcode $PasscodeBox.Password
    }
    catch { Show-Error $_.Exception.Message }
})
$SetupButton.Add_Click({
    try {
        Save-Settings
        $answer = [System.Windows.MessageBox]::Show($window, 'Download and extract the client from this server? The download can be hundreds of megabytes and extraction requires administrator rights.', 'Download client', 'YesNo', 'Question')
        if ($answer -eq 'Yes') { Start-Operation -Action SetupClient -Request @{ server = $settings.server; dataRoot = $dataRoot } }
    }
    catch { Show-Error $_.Exception.Message }
})
$SaveButton.Add_Click({ try { Save-Settings; Set-Theme; $ActivityBox.Text = "Settings saved to $settingsPath" } catch { Show-Error $_.Exception.Message } })
$BrowseButton.Add_Click({
    $dialog = [System.Windows.Forms.FolderBrowserDialog]::new()
    try {
        if (Test-Path -LiteralPath $DownloadBox.Text -PathType Container) { $dialog.SelectedPath = $DownloadBox.Text }
        if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $DownloadBox.Text = $dialog.SelectedPath }
    }
    finally { $dialog.Dispose() }
})
$SearchBox.Add_TextChanged({ Update-Catalog })
$ThemeBox.Add_SelectionChanged({ Set-Theme })
$ServerBox.Add_TextChanged({
    $script:resetConnection = $true
    Set-ConnectionStatus -State Disconnected -Message 'Not connected - select Connect'
})
$ModuleBox.Add_TextChanged({
    $script:resetConnection = $true
    Set-ConnectionStatus -State Disconnected -Message 'Not connected - select Connect'
    Update-ModuleStatus
})
$PasscodeBox.Add_PasswordChanged({
    $script:resetConnection = $true
    Set-ConnectionStatus -State Disconnected -Message 'Not connected - select Connect'
})
$window.Add_Closing({
    param($sender, $eventArgs)
    if ($script:busy) {
        $answer = [System.Windows.MessageBox]::Show($window, 'Cancel the running operation and close? Any server items already imported will remain.', 'Close DeployR Market', 'YesNo', 'Warning')
        if ($answer -ne 'Yes') {
            $eventArgs.Cancel = $true
            return
        }
    }
    try {
        Save-Settings
    }
    catch {
        $answer = [System.Windows.MessageBox]::Show($window, "Could not save settings: $($_.Exception.Message)`n`nClose without saving?", 'DeployR Market', 'YesNo', 'Warning')
        if ($answer -ne 'Yes') { $eventArgs.Cancel = $true }
    }
})

Set-Theme
Update-ModuleStatus
if (Test-Path -LiteralPath $catalogPath) {
    try { Load-Catalog $catalogPath } catch { Show-Error "Unable to load cached catalog: $($_.Exception.Message)" }
}
else { $ActivityBox.Text = 'Select Refresh catalog to load the market.' }
try {
    $null = $window.ShowDialog()
}
finally {
    Stop-Worker
}
