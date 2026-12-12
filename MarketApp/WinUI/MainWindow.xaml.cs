using System.Diagnostics;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.Windows.Storage.Pickers;
using Windows.Graphics;

namespace DeployRMarket;

public sealed partial class MainWindow : Window
{
    private readonly SettingsStore store;
    private readonly WorkerSession worker;
    private readonly MarketSettings settings;
    private List<MarketDefinition> definitions = [];
    private List<ServerInventoryItem> serverItems = [];
    private string? serverSection;
    private List<ContentEditTarget> contentEditTargets = [];
    private CancellationTokenSource? operationCancellation;
    private bool loading = true;
    private bool started;
    private bool busy;
    private bool connected;
    private bool resetConnection = true;
    private bool dialogOpen;
    private bool closing;
    private bool allowClose;
    private string? passcodeWarning;

    public MainWindow()
    {
        store = new SettingsStore(Path.Combine(Environment.GetEnvironmentVariable("ProgramData")
            ?? Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "DeployRMarket"));
        settings = store.Load();
        worker = new WorkerSession(Path.Combine(AppContext.BaseDirectory, "Worker", "MarketWorker.ps1"), store.DataRoot);
        InitializeComponent();
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(AppTitleBar);
        SystemBackdrop = new MicaBackdrop();
        var workArea = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Primary).WorkArea;
        var width = Math.Min(1600, workArea.Width - 60);
        var height = Math.Min(1040, workArea.Height - 60);
        AppWindow.MoveAndResize(new RectInt32(workArea.X + (workArea.Width - width) / 2,
            workArea.Y + (workArea.Height - height) / 2, width, height));
        AppWindow.Closing += Window_Closing;
        Root.ActualThemeChanged += (_, _) => UpdateTitleBarTheme();
        ServerBox.Text = settings.Server;
        DownloadBox.Text = settings.DownloadPath;
        ModuleBox.Text = settings.ModulePath;
        ThemeBox.SelectedIndex = settings.Theme switch { "Light" => 1, "Dark" => 2, _ => 0 };
        OverwriteBox.IsChecked = settings.AlwaysOverwrite;
        SavePasscodeBox.IsChecked = settings.SavePasscode;
        try { PasscodeBox.Password = store.RestorePasscode(settings); }
        catch (Exception exception) when (exception is CryptographicException or FormatException)
        {
            passcodeWarning = "The saved passcode could not be decrypted for this Windows user and computer. Re-enter it in Settings.";
        }
        ApplyTheme();
        loading = false;
        Navigation.SelectedItem = Navigation.MenuItems[0];
    }

    private async void Root_Loaded(object sender, RoutedEventArgs args)
    {
        if (started) return;
        started = true;
        await ExecuteAsync(async token =>
        {
            if (File.Exists(store.CatalogPath)) LoadCatalog(store.CatalogPath);
            await ReadClientInfoAsync(token);
        });
        if (passcodeWarning is not null) Notify("Saved passcode unavailable", passcodeWarning, InfoBarSeverity.Warning);
    }

    private async void Navigation_SelectionChanged(NavigationView sender, NavigationViewSelectionChangedEventArgs args)
    {
        if (loading) return;
        var tag = args.IsSettingsSelected ? "settings" : (args.SelectedItem as NavigationViewItem)?.Tag as string;
        serverSection = tag?.StartsWith("server-", StringComparison.Ordinal) == true ? tag["server-".Length..] : null;
        CatalogPane.Visibility = tag == "steps" ? Visibility.Visible : Visibility.Collapsed;
        SettingsPane.Visibility = tag == "settings" ? Visibility.Visible : Visibility.Collapsed;
        ServerPane.Visibility = serverSection is not null and not "edit" ? Visibility.Visible : Visibility.Collapsed;
        ContentEditPane.Visibility = serverSection == "edit" ? Visibility.Visible : Visibility.Collapsed;
        PlaceholderPane.Visibility = serverSection is null && tag is not ("steps" or "settings") ? Visibility.Visible : Visibility.Collapsed;
        PageTitle.Text = tag switch
        {
            "steps" => "Step definitions", "settings" => "Settings", "applications" => "Applications",
            "scripts" => "Scripts", "tasks" => "Task sequences",
            "server-steps" => "Your custom step definitions", "server-content" => "Your content items",
            "server-boot" => "Windows x64 boot images", "server-edit" => "Bulk edit content", _ => "DeployR Market"
        };
        PageSubtitle.Text = serverSection == "edit" ? "Review and update only the item and version rows you select."
            : serverSection == "content" ? "Browse content, inspect tags, and activate individual versions."
            : serverSection is not null
            ? "Live, read-only information from your connected DeployR server."
            : tag == "settings"
            ? "Your server. Your workspace. Your preferred look."
            : "Discover useful content. Bring it into your deployments.";
        UpdateSelection();
        if (serverSection is not null && connected)
            await ExecuteAsync(serverSection == "edit" ? RefreshContentEditorAsync : RefreshServerInventoryAsync);
    }

    private async Task RefreshServerInventoryAsync(CancellationToken token)
    {
        if (!connected || serverSection is null) throw new InvalidOperationException("Connect to DeployR before browsing server items.");
        serverItems = [];
        FilterServerInventory();
        ServerCount.Text = "No server inventory loaded. If loading fails, use Refresh server to retry.";
        var result = await RunOperationAsync("Inventory",
            new { settings.Server, settings.ModulePath, section = serverSection }, token);
        var inventory = result.Deserialize<ServerInventory>(MarketJson.Options)
            ?? throw new InvalidDataException("The server inventory is invalid.");
        if (inventory.Section != serverSection || inventory.Items is null ||
            inventory.Items.Any(item => string.IsNullOrWhiteSpace(item.Id) || string.IsNullOrWhiteSpace(item.Name) || item.References is null))
            throw new InvalidDataException("The server inventory has missing or invalid items.");
        serverItems = inventory.Items;
        FilterServerInventory();
        if (serverSection == "boot" && ServerList.Items.Count > 0) ServerList.SelectedIndex = 0;
    }

    private void FilterServerInventory()
    {
        if (loading) return;
        var query = ServerSearchBox.Text.Trim();
        var visible = serverItems.Where(item => item.Name.Contains(query, StringComparison.OrdinalIgnoreCase) ||
            item.Summary.Contains(query, StringComparison.OrdinalIgnoreCase) ||
            item.Id.Contains(query, StringComparison.OrdinalIgnoreCase)).ToList();
        ServerList.ItemsSource = visible;
        ServerDetailName.Text = "Select an item";
        ServerDetailId.Text = "";
        ServerDetailText.Text = "Read-only information from your connected DeployR server.";
        ServerReferences.ItemsSource = null;
        ContentVersions.ItemsSource = null;
        ServerCount.Text = visible.Count == 0
            ? (serverItems.Count == 0 ? "No items found on the server for this section." : "No items match your search.")
            : $"{visible.Count} of {serverItems.Count} server item(s)";
    }

    private void ServerSearch_TextChanged(object sender, TextChangedEventArgs args) => FilterServerInventory();

    private async void ServerList_SelectionChanged(object sender, SelectionChangedEventArgs args)
    {
        if (ServerList.SelectedItem is not ServerInventoryItem item) return;
        ShowServerItem(item);
        if (serverSection != "content" || !connected || busy) return;
        await ExecuteAsync(token => LoadServerContentDetailsAsync(item, token));
    }

    private async Task LoadServerContentDetailsAsync(ServerInventoryItem item, CancellationToken token)
    {
        ServerDetailText.Text = "Full content-item details have not loaded. Reselect the item to retry if loading fails.";
        var result = await RunOperationAsync("Inventory",
            new { settings.Server, settings.ModulePath, section = "content", contentId = item.Id }, token);
        var inventory = result.Deserialize<ServerInventory>(MarketJson.Options);
        if (inventory?.Section != "content" || inventory.Items is null || inventory.Items.Count != 1 ||
            inventory.Items[0].Id != item.Id || inventory.Items[0].References is null)
            throw new InvalidDataException("The server did not return the selected content item.");
        ShowServerItem(inventory.Items[0]);
    }

    private async void BootReference_Click(object sender, RoutedEventArgs args)
    {
        if (sender is not HyperlinkButton { Tag: string id } || string.IsNullOrEmpty(id)) return;
        await ExecuteAsync(async token =>
        {
            Navigation.SelectedItem = Navigation.MenuItems.OfType<NavigationViewItem>()
                .Single(item => item.Tag as string == "server-content");
            ServerSearchBox.Text = "";
            await RefreshServerInventoryAsync(token);
            var item = serverItems.SingleOrDefault(item => item.Id == id)
                ?? throw new InvalidDataException($"The referenced content item {id} is no longer available on this server.");
            ServerList.SelectedItem = item;
            await LoadServerContentDetailsAsync(item, token);
        });
    }

    private void ShowServerItem(ServerInventoryItem item)
    {
        ServerDetailName.Text = item.Name;
        ServerDetailId.Text = item.Id;
        ServerDetailText.Text = item.Details;
        ServerReferences.ItemsSource = item.References;
        ContentVersions.ItemsSource = item.Versions;
    }

    private async void ServerRefresh_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(RefreshServerInventoryAsync);

    private async Task RefreshContentEditorAsync(CancellationToken token)
    {
        contentEditTargets = [];
        FilterContentEditor();
        ContentEditCount.Text = "Loading editable metadata. Refresh to retry if loading fails.";
        var result = await RunOperationAsync("EditInventory", new { settings.Server, settings.ModulePath }, token);
        var inventory = result.Deserialize<ContentEditInventory>(MarketJson.Options)
            ?? throw new InvalidDataException("The editable content inventory is invalid.");
        if (inventory.Targets is null || inventory.Targets.Any(target => !Guid.TryParse(target.ContentId, out _) ||
            target.VersionNo is <= 0 || target.Tags is null))
            throw new InvalidDataException("The editable inventory has invalid item or version metadata.");
        contentEditTargets = inventory.Targets;
        FilterContentEditor();
    }

    private void FilterContentEditor()
    {
        if (loading) return;
        ContentEditList.SelectedItems.Clear();
        var query = ContentEditSearch.Text.Trim();
        ContentEditList.ItemsSource = contentEditTargets.Where(target =>
            target.Title.Contains(query, StringComparison.OrdinalIgnoreCase) ||
            target.Summary.Contains(query, StringComparison.OrdinalIgnoreCase)).ToList();
        UpdateContentEditSelection();
    }

    private void UpdateContentEditSelection()
    {
        if (loading) return;
        ContentEditCount.Text = $"{ContentEditList.SelectedItems.Count} selected | {ContentEditList.Items.Count} visible item/version row(s)";
        ContentEditApply.IsEnabled = !busy && connected && ContentEditList.SelectedItems.Count > 0;
    }

    private void ContentEditSearch_Changed(object sender, TextChangedEventArgs args) => FilterContentEditor();
    private void ContentEditSelection_Changed(object sender, SelectionChangedEventArgs args) => UpdateContentEditSelection();
    private async void ContentEditRefresh_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(RefreshContentEditorAsync);

    private async void ActivateVersion_Click(object sender, RoutedEventArgs args)
    {
        if (sender is not Button { Tag: ContentEditTarget target }) return;
        await ExecuteAsync(token => ApplyContentChangesAsync([target], "Active", "None", [], token));
    }

    private async void ContentEditApply_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        var targets = ContentEditList.SelectedItems.Cast<ContentEditTarget>().ToList();
        var status = (string)((ComboBoxItem)ContentEditStatus.SelectedItem).Tag;
        var tagMode = (string)((ComboBoxItem)ContentEditTagMode.SelectedItem).Tag;
        var tags = ContentEditTags.Text.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)
            .Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
        await ApplyContentChangesAsync(targets, status, tagMode, tags, token);
    });

    private async Task ApplyContentChangesAsync(List<ContentEditTarget> targets, string status, string tagMode,
        string[] tags, CancellationToken token)
    {
        if (!connected || targets.Count == 0) throw new InvalidOperationException("Connect and select the exact item/version rows to edit.");
        if (string.IsNullOrEmpty(status) && tagMode == "None") throw new InvalidOperationException("Choose a status or tag change.");
        if (tagMode is "Add" or "Remove" or "Replace" && tags.Length == 0)
            throw new InvalidOperationException("Enter tags, or choose Clear all tags to remove every tag.");
        if (tagMode == "None" && targets.Any(target => target.VersionNo is null))
            throw new InvalidOperationException("Status changes require selecting version rows, not item-tag rows.");
        var statusDescription = string.IsNullOrEmpty(status) ? "Unchanged" : status;
        var tagDescription = tagMode == "None" ? "Unchanged" : tagMode == "Clear" ? "Clear all tags" : $"{tagMode}: {string.Join(", ", tags)}";
        var summary = $"Server: {settings.Server}\nVersion status: {statusDescription} (version rows only)\nTags: {tagDescription}\n\n" +
            string.Join("\n", targets.Select(target => $"{target.Title} [{target.ContentId}] - {target.Summary}")) +
            "\n\nOnly these rows will be changed. Existing metadata is checked before any writes. Changes are not transactional; successful updates are not rolled back if another row fails.";
        if (await AskAsync("Apply content metadata changes?", summary, "Apply changes") != ContentDialogResult.Primary) return;
        var result = await RunOperationAsync("EditContent",
            new { settings.Server, settings.ModulePath, targets, status, tagMode, tags, confirmed = true }, token);
        var outcome = result.Deserialize<ContentEditResult>(MarketJson.Options)
            ?? throw new InvalidDataException("The server returned no metadata-edit results.");
        var outcomeText = $"Updated: {outcome.Updated}, unchanged: {outcome.Unchanged}, failed: {outcome.Failed}.";
        var targetNames = targets.ToDictionary(target => target.Key, target => target.Title);
        var details = string.Join("\n", outcome.Results.Select(row =>
            $"{targetNames.GetValueOrDefault(row.Key, row.Key)}: {row.Outcome}{(string.IsNullOrEmpty(row.Error) ? "" : $" - {row.Error}")}"));
        // Show write outcomes even if the follow-up read fails after a partial update.
        Notify("Content metadata changes", outcomeText, outcome.Failed > 0 ? InfoBarSeverity.Error : InfoBarSeverity.Success);
        ActivityDrawer.IsExpanded = true;
        try
        {
            if (serverSection == "edit") await RefreshContentEditorAsync(token);
            else if (ServerList.SelectedItem is ServerInventoryItem selected) await LoadServerContentDetailsAsync(selected, token);
        }
        finally { ActivityBox.Text += $"\n{outcomeText}\n{details}"; }
    }

    private void LoadCatalog(string path)
    {
        var catalog = JsonSerializer.Deserialize<MarketCatalog>(File.ReadAllText(path), MarketJson.Options)
            ?? throw new InvalidDataException("The catalog is invalid.");
        SetCatalog(catalog);
    }

    private void SetCatalog(MarketCatalog catalog)
    {
        if (catalog.StepDefinitions is null || catalog.StepDefinitions.Count == 0 ||
            catalog.StepDefinitions.Any(item => !Guid.TryParse(item.Id, out _) ||
                string.IsNullOrWhiteSpace(item.Name) || item.ReferencedContentItems is null))
            throw new InvalidDataException("The catalog has missing or invalid step definitions. Refresh the catalog.");
        definitions = catalog.StepDefinitions.OrderBy(item => item.Name, StringComparer.CurrentCultureIgnoreCase).ToList();
        FilterCatalog();
    }

    private void FilterCatalog()
    {
        if (loading) return;
        var selected = CatalogList.SelectedItems.Cast<MarketDefinition>().Select(item => item.Id).ToHashSet();
        var query = SearchBox.Text.Trim();
        var visible = definitions.Where(item => item.Name.Contains(query, StringComparison.OrdinalIgnoreCase) ||
            item.ReferenceSummary.Contains(query, StringComparison.OrdinalIgnoreCase)).ToList();
        CatalogList.ItemsSource = visible;
        foreach (var item in visible.Where(item => selected.Contains(item.Id))) CatalogList.SelectedItems.Add(item);
        CatalogCount.Text = $"{visible.Count} of {definitions.Count} step definitions";
        UpdateSelection();
    }

    private void Search_TextChanged(object sender, TextChangedEventArgs args) => FilterCatalog();

    private void Catalog_SelectionChanged(object sender, SelectionChangedEventArgs args)
    {
        if (loading) return;
        var selected = args.AddedItems.OfType<MarketDefinition>().LastOrDefault()
            ?? CatalogList.SelectedItems.OfType<MarketDefinition>().LastOrDefault();
        DetailName.Text = selected?.Name ?? "Make it yours";
        DetailId.Text = selected?.Id ?? "No selection";
        DetailContent.Text = selected?.ReferenceSummary ?? "Content is checked and imported before its steps.";
        DetailHint.Text = selected is null ? "Choose a step, or select several to import together." : "Step definition from the community market.";
        UpdateSelection();
    }

    private void UpdateSelection()
    {
        if (loading) return;
        var count = CatalogList.SelectedItems.Count;
        SelectionText.Text = count == 0 ? "No steps selected" : $"{count} step(s) selected";
        ImportButton.IsEnabled = !busy && count > 0;
        ImportButton.Content = count > 0 ? $"Import selected ({count})" : "Import selected";
    }

    private void SaveSettings()
    {
        settings.Server = ServerBox.Text.Trim();
        settings.DownloadPath = DownloadBox.Text.Trim();
        settings.ModulePath = ModuleBox.Text.Trim();
        settings.Theme = (string)((ComboBoxItem)ThemeBox.SelectedItem).Content;
        settings.AlwaysOverwrite = OverwriteBox.IsChecked == true;
        settings.SavePasscode = SavePasscodeBox.IsChecked == true;
        store.Save(settings, PasscodeBox.Password);
    }

    private void ApplyTheme()
    {
        Root.RequestedTheme = ThemeBox.SelectedIndex switch
        {
            1 => ElementTheme.Light, 2 => ElementTheme.Dark, _ => ElementTheme.Default
        };
        UpdateTitleBarTheme();
    }

    private void UpdateTitleBarTheme()
    {
        if (!AppWindowTitleBar.IsCustomizationSupported()) return;
        var dark = Root.ActualTheme == ElementTheme.Dark;
        var bar = AppWindow.TitleBar;
        bar.ButtonBackgroundColor = Colors.Transparent;
        bar.ButtonInactiveBackgroundColor = Colors.Transparent;
        bar.ButtonForegroundColor = dark ? Colors.White : Colors.Black;
        bar.ButtonHoverForegroundColor = bar.ButtonForegroundColor;
        bar.ButtonInactiveForegroundColor = Colors.Gray;
        bar.ButtonHoverBackgroundColor = dark
            ? Windows.UI.Color.FromArgb(32, 255, 255, 255)
            : Windows.UI.Color.FromArgb(16, 0, 0, 0);
    }

    private void Theme_Changed(object sender, SelectionChangedEventArgs args)
    {
        if (!loading) ApplyTheme();
    }

    private void ConnectionSetting_Changed(object sender, TextChangedEventArgs args) => InvalidateConnection();
    private void Passcode_Changed(object sender, RoutedEventArgs args) => InvalidateConnection();

    private void InvalidateConnection()
    {
        if (loading) return;
        resetConnection = true;
        SetConnection(null, "Not connected - select Connect");
        VersionText.Text = "Check client or connect to read the selected client's file versions.";
    }

    private void SetConnection(ServerConnection? connection, string? message = null)
    {
        connected = connection is not null;
        ConnectionDot.Fill = new SolidColorBrush(connected ? Colors.MediumSeaGreen : Colors.Gray);
        ConnectionText.Text = message ?? (connection is null ? "Not connected" :
            $"Connected to {connection.Server} | verified {DateTimeOffset.Parse(connection.CheckedAt).ToLocalTime():HH:mm:ss}");
        DisconnectButton.IsEnabled = connected && !busy;
        DisconnectButton.Visibility = connected && !busy ? Visibility.Visible : Visibility.Collapsed;
        foreach (var item in Navigation.MenuItems.OfType<NavigationViewItem>())
            item.IsEnabled = !busy && (item.Tag is not string tag || !tag.StartsWith("server-", StringComparison.Ordinal) || connected);
        if (!connected)
        {
            serverItems = [];
            FilterServerInventory();
            contentEditTargets = [];
            FilterContentEditor();
            if (serverSection is not null) Navigation.SelectedItem = Navigation.MenuItems[0];
        }
    }

    private void UpdateVersions(JsonObject result)
    {
        VersionText.Text = $"Client: {result["clientVersion"]?.GetValue<string>() ?? "unknown (assembly not found)"} | " +
            $"Module: {result["moduleVersion"]?.GetValue<string>() ?? "unknown (manifest not found)"}";
        ToolTipService.SetToolTip(VersionText, ModuleBox.Text);
    }

    private async Task ReadClientInfoAsync(CancellationToken token)
    {
        var outcome = await worker.RunAsync("ClientInfo", new { modulePath = ModuleBox.Text.Trim() }, "", resetConnection,
            new Progress<string>(text => ActivityBox.Text = text), token);
        resetConnection = false;
        if (outcome.Completion.Success) UpdateVersions(outcome.Result!);
        else VersionText.Text = $"Client unavailable: {outcome.Completion.ErrorMessage}";
    }

    private async Task<JsonObject> RunOperationAsync(string action, object request, CancellationToken token, string passcode = "")
    {
        ActivityBox.Text = $"Starting {action}...";
        if (action is "Connect" or "Inventory" or "EditInventory" or "EditContent" or "Preflight" or "Import")
        {
            ConnectionDot.Fill = new SolidColorBrush(Colors.Goldenrod);
            ConnectionText.Text = $"Checking server access: {settings.Server}";
        }
        var outcome = await worker.RunAsync(action, request, passcode, resetConnection,
            new Progress<string>(text => ActivityBox.Text = text), token);
        resetConnection = false;
        if (action is "Connect" or "Inventory" or "EditInventory" or "EditContent" or "Preflight" or "Import")
        {
            SetConnection(outcome.Completion.Connection);
            if (!outcome.Completion.Success && connected)
                ConnectionText.Text += outcome.Completion.ErrorKind == "ImportForbidden" ? " | Import forbidden (403)" : " | Operation failed";
        }
        if (!outcome.Completion.Success)
            throw new InvalidOperationException($"{outcome.Completion.ErrorMessage}\n\nOperation files: {outcome.RunDirectory}");
        return outcome.Result!;
    }

    private void SetBusy(bool value)
    {
        busy = value;
        SettingsPane.IsEnabled = !value;
        CatalogList.IsEnabled = !value;
        SearchBox.IsEnabled = !value;
        RefreshButton.IsEnabled = !value;
        ServerList.IsEnabled = !value;
        ServerSearchBox.IsEnabled = !value;
        ServerRefreshButton.IsEnabled = !value;
        ContentVersions.IsEnabled = !value;
        ServerReferences.IsEnabled = !value;
        foreach (var control in new Control[] { ContentEditList, ContentEditSearch, ContentEditRefresh, ContentEditStatus, ContentEditTagMode, ContentEditTags })
            control.IsEnabled = !value;
        UpdateContentEditSelection();
        ConnectButton.IsEnabled = !value;
        DisconnectButton.IsEnabled = !value && connected;
        DisconnectButton.Visibility = !value && connected ? Visibility.Visible : Visibility.Collapsed;
        CancelButton.IsEnabled = value;
        CancelButton.Visibility = value ? Visibility.Visible : Visibility.Collapsed;
        OperationProgress.Visibility = value ? Visibility.Visible : Visibility.Collapsed;
        foreach (var item in Navigation.MenuItems.OfType<NavigationViewItem>())
            item.IsEnabled = !value && (item.Tag is not string tag || !tag.StartsWith("server-", StringComparison.Ordinal) || connected);
        if (Navigation.SettingsItem is NavigationViewItem settingsItem) settingsItem.IsEnabled = !value;
        UpdateSelection();
    }

    private async Task ExecuteAsync(Func<CancellationToken, Task> operation)
    {
        if (busy) return;
        using var cancellation = new CancellationTokenSource();
        operationCancellation = cancellation;
        SetBusy(true);
        Feedback.IsOpen = false;
        try { await operation(cancellation.Token); }
        catch (OperationCanceledException)
        {
            SetConnection(null, "Not connected - operation cancelled");
            ActivityBox.Text += "\nOperation cancelled. Already imported items and applied metadata changes are not rolled back.";
            Notify("Operation cancelled", "Select Connect to sign in again.", InfoBarSeverity.Warning);
        }
        catch (Exception exception)
        {
            if (exception is WorkerUnavailableException)
            {
                resetConnection = true;
                SetConnection(null, "Worker unavailable - select Connect to retry");
            }
            ActivityDrawer.IsExpanded = true;
            ActivityBox.Text += $"\nERROR: {exception.Message}";
            Notify("Operation failed", exception.Message, InfoBarSeverity.Error);
        }
        finally
        {
            operationCancellation = null;
            SetBusy(false);
        }
    }

    private void Notify(string title, string message, InfoBarSeverity severity)
    {
        Feedback.Title = title;
        Feedback.Message = message;
        Feedback.Severity = severity;
        Feedback.IsOpen = true;
    }

    private async Task<ContentDialogResult> AskAsync(string title, string message, string primary, string close = "Cancel", string secondary = "")
    {
        dialogOpen = true;
        try
        {
            var dialog = new ContentDialog
            {
                XamlRoot = Root.XamlRoot,
                RequestedTheme = Root.RequestedTheme,
                Title = title,
                Content = new ScrollViewer
                {
                    MaxHeight = 420,
                    Content = new TextBlock { Text = message, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true, MaxWidth = 540 }
                },
                PrimaryButtonText = primary,
                SecondaryButtonText = secondary,
                CloseButtonText = close,
                DefaultButton = ContentDialogButton.Close
            };
            return await dialog.ShowAsync();
        }
        finally { dialogOpen = false; }
    }

    private async void Connect_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        SaveSettings();
        var result = await RunOperationAsync("Connect", new { settings.Server, settings.ModulePath }, token, PasscodeBox.Password);
        UpdateVersions(result);
        Notify("Connected", "The authenticated session will be reused for imports.", InfoBarSeverity.Success);
    });

    private async void Refresh_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        var result = await RunOperationAsync("Refresh", new { }, token);
        // Validate the download before replacing the catalog shared with the PowerShell app.
        SetCatalog(result.Deserialize<MarketCatalog>(MarketJson.Options) ?? throw new InvalidDataException("The catalog is invalid."));
        var temporary = store.CatalogPath + ".tmp";
        await File.WriteAllTextAsync(temporary, result.ToJsonString(MarketJson.Options), token);
        File.Move(temporary, store.CatalogPath, overwrite: true);
        Notify("Catalog refreshed", $"{definitions.Count} step definitions are ready to explore.", InfoBarSeverity.Success);
    });

    private async void Import_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        var ids = CatalogList.SelectedItems.Cast<MarketDefinition>().Select(item => item.Id).ToArray();
        if (ids.Length == 0) throw new InvalidOperationException("Select one or more step definitions.");
        SaveSettings();
        if (await AskAsync("Import selected steps?", $"Scan and import {ids.Length} step(s) into {settings.Server}? You can review or skip conflicts before any server changes.", "Scan & import") != ContentDialogResult.Primary) return;
        var result = await RunOperationAsync("Preflight", new { settings.Server, settings.ModulePath, settings.DownloadPath, ids, manifestPath = store.CatalogPath }, token, PasscodeBox.Password);
        var plan = result.Deserialize<ImportPlan>(MarketJson.Options) ?? throw new InvalidDataException("The import scan returned no plan.");
        var decisions = new List<ImportDecision>();
        foreach (var item in plan.Items)
        {
            var action = item.Action;
            if (item.References.Any(id => decisions.Any(decision => decision.Key == $"ContentItem/{id}" && decision.Action == "Skip"))) action = "Skip";
            if (action == "Update" && !settings.AlwaysOverwrite)
            {
                var answer = await AskAsync("Overwrite matching GUID?",
                    $"{item.Type}: {item.Name}\nGUID: {item.Id}\nServer name: {item.ExistingName}\n\nOverwrite this item? Skipping required content also skips dependent steps. Cancel ends the entire import before any writes.",
                    "Overwrite", "Cancel import", "Skip");
                if (answer == ContentDialogResult.None) { NotifyCancelledScan(); return; }
                if (answer == ContentDialogResult.Secondary) action = "Skip";
            }
            if (action is not ("Reuse" or "Skip") && item.NameMatches.Count > 0)
            {
                var matches = string.Join("\n", item.NameMatches.Select(match => $"{match.Name} [{match.Id}]"));
                var answer = await AskAsync("Same name, different GUID",
                    $"{item.Name}\nIncoming GUID: {item.Id}\n\nName-only matches:\n{matches}\n\nContinue with the incoming GUID? Existing name-only matches will not be overwritten or remapped. Duplicate names may result.",
                    "Continue", "Cancel import", "Skip");
                if (answer == ContentDialogResult.None) { NotifyCancelledScan(); return; }
                if (answer == ContentDialogResult.Secondary) action = "Skip";
            }
            decisions.Add(new ImportDecision(item.Key, action, item.NameMatches.Select(match => match.Id).ToArray()));
        }
        var imported = await RunOperationAsync("Import", new { settings.Server, settings.ModulePath, plan.PlanId, decisions, settings.AlwaysOverwrite }, token);
        Notify("Import complete", $"Created: {imported["counts"]?["Create"]}, updated: {imported["counts"]?["Update"]}, reused: {imported["counts"]?["Reuse"]}, skipped: {imported["counts"]?["Skip"]}.", InfoBarSeverity.Success);
        ActivityDrawer.IsExpanded = true;
    });

    private void NotifyCancelledScan() => Notify("Import cancelled", "No server changes were made.", InfoBarSeverity.Informational);

    private async void Setup_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        SaveSettings();
        if (await AskAsync("Download the DeployR client?", "The download can be hundreds of megabytes. Extraction requires running this app as administrator. No task sequence will be started.", "Download") != ContentDialogResult.Primary) return;
        var result = await RunOperationAsync("SetupClient", new { settings.Server, dataRoot = store.DataRoot }, token);
        ModuleBox.Text = result["modulePath"]!.GetValue<string>();
        SaveSettings();
        UpdateVersions(result);
        Notify("Client ready", "The client was extracted into its version-named folder.", InfoBarSeverity.Success);
    });

    private async void ClientInfo_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(ReadClientInfoAsync);

    private async void Save_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(_ =>
    {
        SaveSettings();
        Notify("Settings saved", store.SettingsPath, InfoBarSeverity.Success);
        return Task.CompletedTask;
    });

    private async void Browse_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async _ =>
    {
        var picker = new FolderPicker(AppWindow.Id);
        var folder = await picker.PickSingleFolderAsync();
        if (folder is not null) DownloadBox.Text = folder.Path;
    });

    private async void OpenData_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(_ =>
    {
        Process.Start(new ProcessStartInfo(store.DataRoot) { UseShellExecute = true });
        return Task.CompletedTask;
    });

    private async void Disconnect_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(_ =>
    {
        worker.Stop();
        resetConnection = true;
        SetConnection(null, "Disconnected - select Connect to sign in again");
        Notify("Disconnected", "The app's authenticated session has been discarded.", InfoBarSeverity.Informational);
        return Task.CompletedTask;
    });

    private async void Cancel_Click(object sender, RoutedEventArgs args)
    {
        if (!busy || dialogOpen) return;
        try
        {
            if (await AskAsync("Cancel this operation?", "Already imported items and applied metadata changes will remain on the server. The authenticated worker session will be discarded.", "Cancel operation", "Keep working") != ContentDialogResult.Primary) return;
            operationCancellation?.Cancel();
            worker.Stop();
            resetConnection = true;
            SetConnection(null, "Not connected - operation cancelled");
        }
        catch (Exception exception) { Notify("Cancellation failed", exception.Message, InfoBarSeverity.Error); }
    }

    private async void Window_Closing(AppWindow sender, AppWindowClosingEventArgs args)
    {
        if (allowClose) return;
        args.Cancel = true;
        if (closing || dialogOpen) return;
        closing = true;
        try
        {
            if (busy && await AskAsync("Close DeployR Market?", "Cancel the running operation and close? Already imported items and applied metadata changes will remain.", "Cancel operation & close", "Keep open") != ContentDialogResult.Primary) return;
            try { SaveSettings(); }
            catch (Exception exception)
            {
                if (await AskAsync("Settings could not be saved", $"{exception.Message}\n\nClose without saving?", "Close without saving", "Keep open") != ContentDialogResult.Primary) return;
            }
            operationCancellation?.Cancel();
            worker.Dispose();
            allowClose = true;
            Close();
        }
        catch (Exception exception) { Notify("Unable to close", exception.Message, InfoBarSeverity.Error); }
        finally { closing = false; }
    }
}
