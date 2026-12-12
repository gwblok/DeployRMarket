using System.Text.Json;
using System.Text.Json.Nodes;

namespace DeployRMarket;

public static class MarketJson
{
    public static readonly JsonSerializerOptions Options = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        PropertyNameCaseInsensitive = true,
        WriteIndented = true
    };
}

public sealed class MarketSettings
{
    public string Server { get; set; } = "";
    public string DownloadPath { get; set; } = "";
    public string ModulePath { get; set; } = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
        @"2Pint Software\DeployR\Client\PSModules\DeployR.Utility");
    public string Theme { get; set; } = "System";
    public bool AlwaysOverwrite { get; set; }
    public bool SavePasscode { get; set; }
    public string ProtectedPasscode { get; set; } = "";
}

public sealed class MarketCatalog
{
    public List<MarketDefinition> StepDefinitions { get; set; } = [];
}

public sealed class MarketDefinition
{
    public string Id { get; set; } = "";
    public string Name { get; set; } = "";
    public string JsonFile { get; set; } = "";
    public List<MarketReference> ReferencedContentItems { get; set; } = [];
    public string ReferenceSummary => ReferencedContentItems.Count == 0
        ? "No referenced content"
        : string.Join(", ", ReferencedContentItems.Select(item => item.Name).Distinct());
}

public sealed class MarketReference
{
    public string Id { get; set; } = "";
    public string Name { get; set; } = "";
}

public sealed class ServerInventory
{
    public string Section { get; set; } = "";
    public List<ServerInventoryItem> Items { get; set; } = [];
}

public sealed class ServerInventoryItem
{
    public string Id { get; set; } = "";
    public string Name { get; set; } = "";
    public string Summary { get; set; } = "";
    public string Details { get; set; } = "";
    public List<BootContentReference> References { get; set; } = [];
    public List<ContentEditTarget> Versions { get; set; } = [];
}

public sealed class ContentEditTarget
{
    public string ContentId { get; set; } = "";
    public string Name { get; set; } = "";
    public int? VersionNo { get; set; }
    public string Status { get; set; } = "";
    public List<string> Tags { get; set; } = [];
    public string Key => $"{ContentId}/{VersionNo?.ToString() ?? "item"}";
    public string Title => VersionNo is null ? $"{Name} - item tags" : $"{Name} - v{VersionNo}";
    public string Summary => $"{(VersionNo is null ? "Content item" : Status)} | Tags: {(Tags.Count == 0 ? "None" : string.Join(", ", Tags))}";
    public bool CanActivate => VersionNo is not null && Status != "Active";
    public string AutomationId => $"ContentVersion_{VersionNo}";
}

public sealed class ContentEditInventory
{
    public List<ContentEditTarget> Targets { get; set; } = [];
}

public sealed class ContentEditResult
{
    public int Updated { get; set; }
    public int Failed { get; set; }
    public int Unchanged { get; set; }
    public List<ContentEditOutcome> Results { get; set; } = [];
}

public sealed class ContentEditOutcome
{
    public string Key { get; set; } = "";
    public string Outcome { get; set; } = "";
    public string Error { get; set; } = "";
}

public sealed class BootContentReference
{
    public string Label { get; set; } = "";
    public string Id { get; set; } = "";
    public string Name { get; set; } = "";
    public string Version { get; set; } = "";
    public string DisplayText => string.IsNullOrEmpty(Version) ? Name : $"{Name}  |  v{Version}";
    public bool IsAssigned => !string.IsNullOrEmpty(Id);
}

public sealed class ImportPlan
{
    public string PlanId { get; set; } = "";
    public List<ImportPlanItem> Items { get; set; } = [];
}

public sealed class ImportPlanItem
{
    public string Key { get; set; } = "";
    public string Type { get; set; } = "";
    public string Id { get; set; } = "";
    public string Name { get; set; } = "";
    public string Action { get; set; } = "";
    public string ExistingName { get; set; } = "";
    public List<MarketReference> NameMatches { get; set; } = [];
    public List<string> References { get; set; } = [];
}

public sealed record ImportDecision(string Key, string Action, string[] ApprovedNameIds);
public sealed record ServerConnection(string Server, string CheckedAt);
public sealed record WorkerCompletion(bool Success, string? ErrorMessage, string? ErrorKind, ServerConnection? Connection);
public sealed record WorkerResult(string RunDirectory, WorkerCompletion Completion, JsonObject? Result);
