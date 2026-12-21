using System.Text.Json.Nodes;

namespace PaperTodo;

/// <summary>Track all content mutations at save, including undo, titles and columns.</summary>
public sealed class SyncChangeTracker
{
    private Dictionary<string, (bool Visible, PaperDesktopPosition? Position, PaperDesktopSize? Size)> _desktop = new(StringComparer.Ordinal);
    private Dictionary<string, (string Content, long Time, string? Parent)> _baseline = new(StringComparer.Ordinal);
    private static string Fingerprint(JsonObject json)
    {
        json.Remove("updatedAt");
        return SyncProtocol.Canonical(json);
    }
    private Dictionary<string, long?> _paperOrder = new(StringComparer.Ordinal);
    private sealed record KnowledgeSnapshot(string Text, string Move, Dictionary<string, long> TextVersion,
        Dictionary<string, long> MoveVersion, string TextConflicts, string MoveConflicts);
    private Dictionary<(string Paper, string Node), KnowledgeSnapshot> _knowledge = new();

    public SyncChangeTracker Clone() => (SyncChangeTracker)MemberwiseClone();

    private static Dictionary<(string, string), KnowledgeSnapshot> KnowledgeState(AppState state)
    {
        var result = new Dictionary<(string, string), KnowledgeSnapshot>();
        foreach (var paper in state.Papers.Where(p => p.Type == PaperTypes.Knowledge))
        {
            var conflicts = paper.KnowledgeConflicts.ToLookup(c => (c.NodeId, c.Kind));
            foreach (var node in paper.KnowledgeNodes)
            {
                string Conflicts(string kind) => string.Join("\n", conflicts[(node.Id, kind)]
                    .Select(KnowledgeSync.ConflictKey).Order(StringComparer.Ordinal));
                result[(paper.Id, node.Id)] = new(SyncProtocol.Canonical(KnowledgeSync.Group(node, "text")),
                    SyncProtocol.Canonical(KnowledgeSync.Group(node, "move")), KnowledgeSync.Join(node.TextVersion),
                    KnowledgeSync.Join(node.MoveVersion), Conflicts("text"), Conflicts("move"));
            }
        }
        return result;
    }

    public void Capture(AppState state)
    {
        _baseline = Snapshot(state);
        _paperOrder = state.Papers.ToDictionary(p => p.Id, p => p.PaperOrder, StringComparer.Ordinal);
        _desktop = state.Papers.ToDictionary(p => p.Id, p => (p.IsVisible, p.DesktopPosition, p.DesktopSize), StringComparer.Ordinal);
        _knowledge = KnowledgeState(state);
    }
    private static Dictionary<string, (string Content, long Time, string? Parent)> Snapshot(AppState state)
    {
        var snapshot = new Dictionary<string, (string, long, string?)>(StringComparer.Ordinal);
        foreach (var paper in state.Papers)
        {
            var kind = paper.Type == PaperTypes.Knowledge ? "knowledgePaper:" : "paper:";
            snapshot[kind + paper.Id] = (Fingerprint(SyncProtocol.PaperContent(paper)), paper.UpdatedAt, null);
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
        var nodes = KnowledgeState(state);
        foreach (var paper in state.Papers.Where(p => p.Type == PaperTypes.Knowledge))
        {
            foreach (var node in paper.KnowledgeNodes)
            {
                var current = nodes[(paper.Id, node.Id)];
                var old = _knowledge.GetValueOrDefault((paper.Id, node.Id));
                if (old == null || current.Text != old.Text || current.TextConflicts != old.TextConflicts)
                {
                    changed = true;
                    if (old == null ? node.TextVersion.Count == 0 : !KnowledgeSync.Dominates(node.TextVersion, old.TextVersion))
                        node.TextVersion = KnowledgeSync.Advance(state.KnowledgeActorId, node.TextVersion, old?.TextVersion ?? []);
                    paper.KnowledgeConflicts.RemoveAll(c => c.NodeId == node.Id && c.Kind == "text");
                }
                if (old == null || current.Move != old.Move || current.MoveConflicts != old.MoveConflicts)
                {
                    changed = true;
                    if (old == null ? node.MoveVersion.Count == 0 : !KnowledgeSync.Dominates(node.MoveVersion, old.MoveVersion))
                        node.MoveVersion = KnowledgeSync.Advance(state.KnowledgeActorId, node.MoveVersion, old?.MoveVersion ?? []);
                    paper.KnowledgeConflicts.RemoveAll(c => c.NodeId == node.Id && c.Kind == "move");
                }
            }
        }
        foreach (var (key, old) in _knowledge.Where(entry => !nodes.ContainsKey(entry.Key)))
        {
            changed = true;
            var existing = state.SyncTombstones.FirstOrDefault(t =>
                t.Type == "knowledgeNode" && t.Id == key.Node && t.ParentPaperId == key.Paper);
            var lastSeen = KnowledgeSync.Join(old.TextVersion, old.MoveVersion);
            if (existing != null)
            {
                if (!KnowledgeSync.Dominates(existing.DeleteVersion, lastSeen))
                    existing.DeleteVersion = KnowledgeSync.Advance(state.KnowledgeActorId, existing.DeleteVersion, lastSeen);
                continue;
            }
            state.SyncTombstones.Add(new()
            {
                Type = "knowledgeNode", Id = key.Node, ParentPaperId = key.Paper, DeletedAt = now,
                DeleteVersion = KnowledgeSync.Advance(state.KnowledgeActorId, lastSeen)
            });
        }
        foreach (var paper in state.Papers)
        {
            if (_desktop.TryGetValue(paper.Id, out var layout))
            {
                if (layout.Visible != paper.IsVisible)
                {
                    var version = NextDesktopRevision(paper.DesktopVisibility?.UpdatedAt ?? 0, now);
                    paper.DesktopVisibility = new(paper.IsVisible, version);
                    changed = true;
                }
                changed |= paper.DesktopPosition != layout.Position || paper.DesktopSize != layout.Size;
            }
            var key = (paper.Type == PaperTypes.Knowledge ? "knowledgePaper:" : "paper:") + paper.Id;
            if (_baseline.TryGetValue(key, out var old) && old.Content != snapshot[key].Content)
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

    internal static long NextDesktopRevision(long previous, long now) =>
        Math.Max(now, previous == long.MaxValue ? previous : previous + 1);
}
