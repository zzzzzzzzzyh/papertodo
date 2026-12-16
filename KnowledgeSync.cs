using System.Text.Json;
using System.Text.Json.Nodes;

namespace PaperTodo;

public sealed class KnowledgeConflict
{
    public string NodeId { get; set; } = "";
    public string Kind { get; set; } = "";
    public KnowledgeNode Candidate { get; set; } = new();
}

public static class KnowledgeSync
{
    private static readonly string[] TextFields = ["title", "content", "summary"];
    private static readonly string[] MoveFields = ["parentId", "order", "placement"];

    public static Dictionary<string, long> Join(params Dictionary<string, long>[] vectors)
    {
        var result = new Dictionary<string, long>(StringComparer.Ordinal);
        foreach (var vector in vectors)
            foreach (var (actor, count) in vector)
                if (count > result.GetValueOrDefault(actor)) result[actor] = count;
        return result;
    }

    public static bool Covers(Dictionary<string, long> a, Dictionary<string, long> b) =>
        b.All(pair => a.GetValueOrDefault(pair.Key) >= pair.Value);

    public static bool Dominates(Dictionary<string, long> a, Dictionary<string, long> b) =>
        Covers(a, b) && !Covers(b, a);

    public static Dictionary<string, long> Advance(string actor, params Dictionary<string, long>[] vectors)
    {
        var result = Join(vectors);
        result[actor] = checked(result.GetValueOrDefault(actor) + 1);
        return result;
    }

    internal static JsonObject Node(KnowledgeNode value)
    {
        var result = JsonSerializer.SerializeToNode(value, SyncProtocol.JsonOptions)!.AsObject();
        if (value.PresentSyncFields != null)
            foreach (var key in result.Select(x => x.Key).ToList())
                if (!value.PresentSyncFields.Contains(key)) result.Remove(key);
        return result;
    }

    private static string[] Fields(string kind) => kind == "text" ? TextFields : MoveFields;
    private static string VersionKey(string kind) => kind == "text" ? "textVersion" : "moveVersion";
    internal static Dictionary<string, long> Version(KnowledgeNode node, string kind) =>
        kind == "text" ? node.TextVersion : node.MoveVersion;

    internal static JsonObject Group(KnowledgeNode node, string kind)
    {
        var json = Node(node);
        var result = new JsonObject();
        foreach (var field in Fields(kind))
            if (json.ContainsKey(field)) result[field] = json[field]?.DeepClone();
        return result;
    }

    private static string CandidateKey(KnowledgeNode node, string kind) =>
        SyncProtocol.Canonical(Group(node, kind)) + SyncProtocol.Canonical(
            JsonSerializer.SerializeToNode(Version(node, kind), SyncProtocol.JsonOptions));

    internal static string ConflictKey(KnowledgeConflict conflict) =>
        conflict.NodeId + ":" + conflict.Kind + ":" + CandidateKey(conflict.Candidate, conflict.Kind);

    private static int Compare(KnowledgeNode a, KnowledgeNode b, string kind)
    {
        if (kind == "move")
        {
            var manual = (b.Placement == KnowledgePlacements.Manual).CompareTo(a.Placement == KnowledgePlacements.Manual);
            if (manual != 0) return manual;
            var parent = string.CompareOrdinal(a.ParentId ?? "", b.ParentId ?? "");
            if (parent != 0) return parent;
            var order = a.Order.CompareTo(b.Order);
            if (order != 0) return order;
        }
        return string.CompareOrdinal(CandidateKey(a, kind), CandidateKey(b, kind));
    }

    private static IEnumerable<KnowledgeNode> Branches(KnowledgeNode node, string kind,
        ILookup<(string, string), KnowledgeConflict> conflicts)
    {
        var stored = conflicts[(node.Id, kind)].Select(c => c.Candidate);
        return stored.Any() ? stored : [node];
    }

    private static void MergeGroup(JsonObject output, string id, string kind, IEnumerable<KnowledgeNode> candidates,
        List<KnowledgeConflict> conflicts)
    {
        var defaults = Group(new KnowledgeNode { Id = id }, kind);
        foreach (var field in Fields(kind))
            if (output.ContainsKey(field)) defaults[field] = output[field]?.DeepClone();
        KnowledgeNode Complete(KnowledgeNode node)
        {
            var raw = defaults.DeepClone().AsObject();
            foreach (var entry in Group(node, kind)) raw[entry.Key] = entry.Value?.DeepClone();
            raw["id"] = id;
            raw[VersionKey(kind)] = JsonSerializer.SerializeToNode(Version(node, kind), SyncProtocol.JsonOptions);
            return raw.Deserialize<KnowledgeNode>(SyncProtocol.JsonOptions)!;
        }
        var all = candidates.Select(Complete).DistinctBy(node => CandidateKey(node, kind)).ToList();
        var frontier = all.Where(node => !all.Any(other => Dominates(Version(other, kind), Version(node, kind)))).ToList();
        frontier.Sort((a, b) => Compare(a, b, kind));
        var winner = Group(frontier[0], kind);
        foreach (var entry in winner) output[entry.Key] = entry.Value?.DeepClone();
        output[VersionKey(kind)] = JsonSerializer.SerializeToNode(
            Join(all.Select(node => Version(node, kind)).ToArray()), SyncProtocol.JsonOptions);
        if (frontier.Count <= 1) return;
        // Keep the winning branch too, so an aggregate vector never stands in for its original version.
        foreach (var alternative in frontier)
        {
            var branch = Group(alternative, kind);
            branch["id"] = id;
            branch[VersionKey(kind)] = JsonSerializer.SerializeToNode(Version(alternative, kind), SyncProtocol.JsonOptions);
            conflicts.Add(new() { NodeId = id, Kind = kind, Candidate = branch.Deserialize<KnowledgeNode>(SyncProtocol.JsonOptions)! });
        }
    }

    private static void PreserveRecovery(SyncTombstone deleted, KnowledgeNode merged,
        IEnumerable<KnowledgeNode> texts)
    {
        foreach (var node in texts)
        {
            if (Covers(deleted.DeleteVersion, node.TextVersion)) continue;
            var json = Node(merged);
            foreach (var entry in Group(node, "text")) json[entry.Key] = entry.Value?.DeepClone();
            json["textVersion"] = JsonSerializer.SerializeToNode(node.TextVersion, SyncProtocol.JsonOptions);
            deleted.RecoveryNodes.Add(json.Deserialize<KnowledgeNode>(SyncProtocol.JsonOptions)!);
        }
        deleted.RecoveryNodes = RecoveryUnion(deleted.RecoveryNodes);
    }

    internal static List<KnowledgeNode> RecoveryUnion(IEnumerable<KnowledgeNode> nodes) =>
        nodes.GroupBy(n => CandidateKey(n, "text"), StringComparer.Ordinal)
            .Select(group => group.OrderBy(n => SyncProtocol.Canonical(Node(n)), StringComparer.Ordinal).First())
            .OrderBy(n => CandidateKey(n, "text"), StringComparer.Ordinal).ToList();

    internal static void Merge(PaperData result, PaperData? local, PaperData? remote,
        IReadOnlyDictionary<string, SyncTombstone> tombstones)
    {
        var left = (local?.KnowledgeNodes ?? []).ToDictionary(n => n.Id, StringComparer.Ordinal);
        var right = (remote?.KnowledgeNodes ?? []).ToDictionary(n => n.Id, StringComparer.Ordinal);
        var leftConflicts = (local?.KnowledgeConflicts ?? []).ToLookup(c => (c.NodeId, c.Kind));
        var rightConflicts = (remote?.KnowledgeConflicts ?? []).ToLookup(c => (c.NodeId, c.Kind));
        result.KnowledgeConflicts = [];
        result.KnowledgeNodes = [];
        foreach (var id in left.Keys.Concat(right.Keys).Distinct().Order(StringComparer.Ordinal))
        {
            var a = left.GetValueOrDefault(id);
            var b = right.GetValueOrDefault(id);
            var output = a != null && b != null ? SyncProtocol.MergeFields(Node(a), Node(b), 0, 0) : Node((a ?? b)!);
            IEnumerable<KnowledgeNode> Candidates(string kind) =>
                (a == null ? [] : Branches(a, kind, leftConflicts))
                .Concat(b == null ? [] : Branches(b, kind, rightConflicts));
            MergeGroup(output, id, "text", Candidates("text"), result.KnowledgeConflicts);
            MergeGroup(output, id, "move", Candidates("move"), result.KnowledgeConflicts);
            var node = output.Deserialize<KnowledgeNode>(SyncProtocol.JsonOptions)!;
            if (tombstones.TryGetValue($"knowledgeNode:{result.Id}:{id}", out var deleted))
            {
                var text = result.KnowledgeConflicts.Where(c => c.NodeId == id && c.Kind == "text").Select(c => c.Candidate).ToList();
                PreserveRecovery(deleted, node, text.Count == 0 ? [node] : text);
                result.KnowledgeConflicts.RemoveAll(c => c.NodeId == id);
                continue;
            }
            result.KnowledgeNodes.Add(node);
        }
    }

    public static HashSet<string> PendingInView(PaperData paper)
    {
        var parents = paper.KnowledgeNodes.ToDictionary(n => n.Id,
            n => n.Placement == KnowledgePlacements.Pending ? null : n.ParentId, StringComparer.Ordinal);
        var pending = new HashSet<string>(StringComparer.Ordinal);
        var visited = new HashSet<string>(StringComparer.Ordinal);
        foreach (var (id, parent) in parents)
        {
            if (parent != null && !parents.ContainsKey(parent)) pending.Add(id);
            var path = new Dictionary<string, int>(StringComparer.Ordinal);
            string? current = id;
            while (current != null && parents.ContainsKey(current) && !visited.Contains(current))
            {
                if (path.TryGetValue(current, out var start))
                {
                    pending.Add(path.Where(pair => pair.Value >= start).Select(pair => pair.Key).Max(StringComparer.Ordinal)!);
                    break;
                }
                path[current] = path.Count;
                current = parents[current];
            }
            visited.UnionWith(path.Keys);
        }
        return pending;
    }
}
