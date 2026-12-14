using System.Text.Json.Nodes;

namespace PaperTodo;

/// <summary>Track all content mutations at save, including undo, titles and columns.</summary>
public sealed class SyncChangeTracker
{
    private Dictionary<string, (string Content, long Time, string? Parent)> _baseline = new(StringComparer.Ordinal);
    private static string Fingerprint(JsonObject json)
    {
        json.Remove("updatedAt");
        return SyncProtocol.Canonical(json);
    }
    private Dictionary<string, long?> _paperOrder = new(StringComparer.Ordinal);
    public void Capture(AppState state)
    {
        _baseline = Snapshot(state);
        _paperOrder = state.Papers.ToDictionary(p => p.Id, p => p.PaperOrder, StringComparer.Ordinal);
    }
    private static Dictionary<string, (string Content, long Time, string? Parent)> Snapshot(AppState state)
    {
        var snapshot = new Dictionary<string, (string, long, string?)>(StringComparer.Ordinal);
        foreach (var paper in state.Papers)
        {
            snapshot["paper:" + paper.Id] = (Fingerprint(SyncProtocol.PaperContent(paper)), paper.UpdatedAt, null);
            foreach (var item in paper.Items)
                snapshot["item:" + item.Id] = (Fingerprint(SyncProtocol.Item(item)), item.UpdatedAt, paper.Id);
        }
        return snapshot;
    }
    public bool Update(AppState state)
    {
        var snapshot = Snapshot(state);
        // A settings or window geometry save is not an edit of shared content.
        var changed = _baseline.Count != snapshot.Count ||
            snapshot.Any(e => !_baseline.TryGetValue(e.Key, out var old) || old.Content != e.Value.Content || old.Parent != e.Value.Parent) ||
            state.Papers.Any(p => !_paperOrder.TryGetValue(p.Id, out var rank) || p.PaperOrder != rank);
        var now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        foreach (var paper in state.Papers)
        {
            if (_baseline.TryGetValue("paper:" + paper.Id, out var old) && old.Content != snapshot["paper:" + paper.Id].Content)
                paper.UpdatedAt = Math.Max(now, Math.Max(paper.UpdatedAt, old.Time) + 1);
            foreach (var item in paper.Items)
                if (_baseline.TryGetValue("item:" + item.Id, out old) && old.Content != snapshot["item:" + item.Id].Content)
                    item.UpdatedAt = Math.Max(now, Math.Max(item.UpdatedAt, old.Time) + 1);
        }
        foreach (var entry in _baseline.Where(e => !snapshot.ContainsKey(e.Key)))
        {
            var split = entry.Key.IndexOf(':');
            var type = entry.Key[..split];
            var id = entry.Key[(split + 1)..];
            var tombstone = new SyncTombstone { Type = type, Id = id, ParentPaperId = entry.Value.Parent, DeletedAt = Math.Max(now, entry.Value.Time + 1) };
            var existing = state.SyncTombstones.FirstOrDefault(t => SyncProtocol.TombstoneKey(t) == SyncProtocol.TombstoneKey(tombstone));
            if (existing == null) state.SyncTombstones.Add(tombstone);
            else existing.DeletedAt = Math.Max(existing.DeletedAt, tombstone.DeletedAt);
        }
        Capture(state);
        return changed;
    }
}
