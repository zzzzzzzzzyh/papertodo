using System.Text.Json;
using System.Text.Json.Nodes;

namespace PaperTodo;

public sealed class DataMergeResult
{
    public AppState MergedState { get; set; } = new();
    public bool HasChangesToLocal { get; set; }
    public bool HasChangesToRemote { get; set; }
    public int PapersAdded { get; set; }
    public int PapersUpdated { get; set; }
    public int PapersDeleted { get; set; }
    public int ItemsAdded { get; set; }
    public int ItemsUpdated { get; set; }
    public int ItemsDeleted { get; set; }
}

public static class DataMergeEngine
{
    public static DataMergeResult Merge(AppState localState, AppState remoteState, SyncChannel? channel = null,
        Func<PaperData, PaperDesktopPosition>? captureDesktopPosition = null)
    {
        ArgumentNullException.ThrowIfNull(localState);
        ArgumentNullException.ThrowIfNull(remoteState);
        var mergedState = SyncProtocol.Clone(localState);
        var tombstones = new Dictionary<string, SyncTombstone>(StringComparer.Ordinal);
        void Add(SyncTombstone tombstone)
        {
            if (string.IsNullOrWhiteSpace(tombstone.Id)) return;
            var key = SyncProtocol.TombstoneKey(tombstone);
            if (!tombstones.TryGetValue(key, out var previous))
            {
                tombstones[key] = SyncProtocol.Clone(tombstone);
                return;
            }
            var a = JsonSerializer.SerializeToNode(previous, SyncProtocol.JsonOptions)!.AsObject();
            var b = JsonSerializer.SerializeToNode(tombstone, SyncProtocol.JsonOptions)!.AsObject();
            var joined = SyncProtocol.MergeFields(a, b, previous.DeletedAt, tombstone.DeletedAt)
                .Deserialize<SyncTombstone>(SyncProtocol.JsonOptions)!;
            joined.DeleteVersion = KnowledgeSync.Join(previous.DeleteVersion, tombstone.DeleteVersion);
            joined.RecoveryNodes = KnowledgeSync.RecoveryUnion(previous.RecoveryNodes.Concat(tombstone.RecoveryNodes));
            tombstones[key] = joined;
        }
        foreach (var state in new[] { localState, remoteState })
        {
            foreach (var t in state.SyncTombstones) Add(t);
            foreach (var p in state.Papers)
            {
                var ownChannel = p.Type == PaperTypes.Knowledge ? SyncChannel.Knowledge : SyncChannel.Standard;
                if (channel != null && ownChannel != channel) continue;
                if (p.IsDeleted) Add(new() { Id = p.Id, Type = p.Type == PaperTypes.Knowledge ? "knowledgePaper" : "paper", DeletedAt = p.UpdatedAt });
                foreach (var i in p.Items.Where(i => i.IsDeleted))
                    Add(new() { Id = i.Id, Type = "item", ParentPaperId = p.Id, DeletedAt = i.UpdatedAt });
            }
        }
        // Offline clients may return after more than 30 days. Do not expire deletions.
        bool Deleted(string type, string id, string? parent, long modified) =>
            tombstones.Values.Any(t => t.Type == type && t.Id == id &&
                (type == "paper" || string.IsNullOrEmpty(t.ParentPaperId) || t.ParentPaperId == parent) && t.DeletedAt >= modified);

        var local = localState.Papers.ToDictionary(p => p.Id, StringComparer.Ordinal);
        var remote = remoteState.Papers.ToDictionary(p => p.Id, StringComparer.Ordinal);
        // Break simultaneous reorder ties once for the whole list, not separately per rank.
        var preferRemoteOrder = local.Keys.Intersect(remote.Keys).OrderBy(id => id, StringComparer.Ordinal)
            .Where(id => local[id].PaperOrder != null && remote[id].PaperOrder != null &&
                         local[id].PaperOrderUpdatedAt == remote[id].PaperOrderUpdatedAt &&
                         local[id].PaperOrder != remote[id].PaperOrder)
            .Select(id => remote[id].PaperOrder < local[id].PaperOrder).FirstOrDefault();
        var papers = new List<PaperData>();
        var localCopies = mergedState.Papers.ToDictionary(p => p.Id, StringComparer.Ordinal);
        foreach (var id in local.Keys.Concat(remote.Keys).Distinct(StringComparer.Ordinal))
        {
            local.TryGetValue(id, out var lp);
            remote.TryGetValue(id, out var rp);
            var knowledge = (lp ?? rp)!.Type == PaperTypes.Knowledge;
            if (lp != null && rp != null && (lp.Type == PaperTypes.Knowledge) != (rp.Type == PaperTypes.Knowledge))
                throw new JsonException("Same paper ID appeared in both sync channels.");
            var paperChannel = knowledge ? SyncChannel.Knowledge : SyncChannel.Standard;
            if (channel != null && paperChannel != channel)
            {
                if (lp != null) papers.Add(localCopies[id]);
                continue;
            }
            if (!knowledge && Deleted("paper", id, null, Math.Max(lp?.UpdatedAt ?? 0, rp?.UpdatedAt ?? 0))) continue;
            var paper = SyncProtocol.Clone(lp ?? rp!);
            if (lp != null && rp != null)
            {
                var fields = SyncProtocol.MergeFields(SyncProtocol.PaperContent(lp), SyncProtocol.PaperContent(rp), lp.UpdatedAt, rp.UpdatedAt);
                var full = JsonSerializer.SerializeToNode(lp, SyncProtocol.JsonOptions)!.AsObject();
                foreach (var entry in fields) full[entry.Key] = entry.Value?.DeepClone();
                paper = full.Deserialize<PaperData>(SyncProtocol.JsonOptions)!;
                if (rp.PaperOrder != null && (lp.PaperOrder == null || rp.PaperOrderUpdatedAt > lp.PaperOrderUpdatedAt ||
                    rp.PaperOrderUpdatedAt == lp.PaperOrderUpdatedAt && preferRemoteOrder))
                {
                    paper.PaperOrder = rp.PaperOrder;
                    paper.PaperOrderUpdatedAt = rp.PaperOrderUpdatedAt;
                }
            }
            MergeDesktopLayout(paper, lp, rp, captureDesktopPosition);
            paper.PresentSyncFields = null;
            paper.IsDeleted = false;
            if (knowledge)
            {
                KnowledgeSync.Merge(paper, lp, rp, tombstones);
                if (!tombstones.ContainsKey($"knowledgePaper::{id}")) papers.Add(paper);
                continue;
            }
            var li = (lp?.Items ?? new()).ToDictionary(i => i.Id, StringComparer.Ordinal);
            var ri = (rp?.Items ?? new()).ToDictionary(i => i.Id, StringComparer.Ordinal);
            var items = new List<PaperItem>();
            foreach (var itemId in li.Keys.Concat(ri.Keys).Distinct(StringComparer.Ordinal))
            {
                li.TryGetValue(itemId, out var a);
                ri.TryGetValue(itemId, out var b);
                if (Deleted("item", itemId, id, Math.Max(a?.UpdatedAt ?? 0, b?.UpdatedAt ?? 0))) continue;
                var item = a != null && b != null
                    ? SyncProtocol.MergeFields(SyncProtocol.Item(a), SyncProtocol.Item(b), a.UpdatedAt, b.UpdatedAt).Deserialize<PaperItem>(SyncProtocol.JsonOptions)!
                    : SyncProtocol.Clone(a ?? b!);
                item.PresentSyncFields = null;
                item.IsDeleted = false;
                items.Add(item);
            }
            paper.Items = items.OrderBy(i => i.Order).ThenBy(i => i.Id, StringComparer.Ordinal).ToList();
            papers.Add(paper);
        }
        mergedState.Papers = papers;
        mergedState.SyncTombstones = tombstones.Values.OrderBy(SyncProtocol.TombstoneKey, StringComparer.Ordinal).ToList();
        var document = SyncProtocol.Document(mergedState, channel);
        return new DataMergeResult
        {
            MergedState = mergedState,
            HasChangesToLocal = !JsonNode.DeepEquals(document, SyncProtocol.Document(localState, channel)),
            HasChangesToRemote = !JsonNode.DeepEquals(document, SyncProtocol.Document(remoteState, channel)),
            PapersAdded = papers.Count(p => !local.ContainsKey(p.Id)),
            PapersDeleted = local.Count - papers.Count(p => local.ContainsKey(p.Id)),
            PapersUpdated = papers.Count(p => local.TryGetValue(p.Id, out var old) && !JsonNode.DeepEquals(SyncProtocol.Paper(old), SyncProtocol.Paper(p)))
        };
    }

    private static void MergeDesktopLayout(PaperData paper, PaperData? local, PaperData? remote,
        Func<PaperData, PaperDesktopPosition>? capturePosition)
    {
        var a = local?.DesktopVisibility;
        var b = remote?.DesktopVisibility;
        var visibility = b != null && (a == null || b.UpdatedAt > a.UpdatedAt ||
            b.UpdatedAt == a.UpdatedAt && b.Visible && !a.Visible) ? b : a;
        var size = local?.DesktopSize;
        if (remote?.DesktopSize is { } other && other.IsValid() &&
            (size == null || other.UpdatedAt > size.UpdatedAt || other.UpdatedAt == size.UpdatedAt &&
                (other.Width > size.Width || other.Width == size.Width && other.Height > size.Height)))
        {
            size = other;
            (paper.Width, paper.Height) = (size.Width, size.Height);
        }
        if (size == null && local != null && capturePosition != null)
            size = new(local.Width, local.Height, 1);
        paper.DesktopSize = size;
        var x = local?.DesktopPosition;
        var y = remote?.DesktopPosition;
        var position = y != null && (x == null || y.UpdatedAt > x.UpdatedAt ||
            y.UpdatedAt == x.UpdatedAt && (y.XRatio > x.XRatio || y.XRatio == x.XRatio && y.YRatio > x.YRatio)) ? y : x;

        if (visibility != null && visibility != a) paper.IsVisible = visibility.Visible;
        paper.DesktopVisibility = visibility ?? (capturePosition != null && local != null ? new(local.IsVisible, 1) : null);
        paper.DesktopPosition = position ?? (local != null ? capturePosition?.Invoke(local) : null);
    }
}
