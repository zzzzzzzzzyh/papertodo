using System.Text.Json;
using System.Text.Json.Serialization;

namespace PaperTodo;

public sealed class KnowledgeNode
{
    public string Id { get; set; } = Guid.NewGuid().ToString();
    public string? ParentId { get; set; }
    public long Order { get; set; } = 1024;
    public string Placement { get; set; } = KnowledgePlacements.Pending;
    public string Title { get; set; } = "";
    public string Content { get; set; } = "";
    public string Summary { get; set; } = "";
    // Keep the legacy wire fields so earlier clients can still display and edit nodes.
    [JsonIgnore]
    public string Text => string.Join("\n\n", new[]
    {
        Title == KnowledgeSearch.DisplayTitle(Content) ? "" : Title,
        Content,
        Summary
    }.Where(value => !string.IsNullOrWhiteSpace(value)).Distinct(StringComparer.Ordinal));

    [JsonIgnore]
    internal string DisplayText => KnowledgeSearch.DisplayTitle(Text);

    internal void SetText(string text)
    {
        Content = text;
        Title = KnowledgeSearch.DisplayTitle(text);
        Summary = "";
    }

    public Dictionary<string, long> TextVersion { get; set; } = new(StringComparer.Ordinal);
    public Dictionary<string, long> MoveVersion { get; set; } = new(StringComparer.Ordinal);
    [JsonIgnore]
    public HashSet<string>? PresentSyncFields { get; set; }
    [JsonExtensionData]
    public Dictionary<string, JsonElement>? ExtraFields { get; set; }
}

public static class KnowledgePlacements
{
    public const string Pending = "pending";
    public const string Auto = "auto";
    public const string Manual = "manual";
}
