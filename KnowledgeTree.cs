namespace PaperTodo;

internal sealed class KnowledgeTree
{
    private readonly Dictionary<string, string?> _parents;
    private readonly Dictionary<string, List<KnowledgeNode>> _children;
    private readonly HashSet<string> _repaired;
    private const string Root = "";
    private const string Pending = "\0";

    public KnowledgeTree(PaperData paper)
    {
        Nodes = paper.KnowledgeNodes.ToDictionary(node => node.Id, StringComparer.Ordinal);
        _repaired = KnowledgeSync.PendingInView(paper).ToHashSet(StringComparer.Ordinal);
        _parents = Nodes.Values.ToDictionary(node => node.Id,
            node => IsPending(node) ? Pending : node.ParentId, StringComparer.Ordinal);
        _children = Nodes.Values.GroupBy(node => _parents[node.Id] ?? Root)
            .ToDictionary(group => group.Key, group => group.OrderBy(n => n.Order)
                .ThenBy(n => n.Id, StringComparer.Ordinal).ToList(), StringComparer.Ordinal);
    }

    public Dictionary<string, KnowledgeNode> Nodes { get; }
    public IReadOnlyList<KnowledgeNode> PendingNodes => Children(Pending);
    public IReadOnlyList<KnowledgeNode> Children(string? parent) => _children.TryGetValue(parent ?? Root, out var children) ? children : [];
    public bool IsPending(KnowledgeNode node) => node.Placement == KnowledgePlacements.Pending || _repaired.Contains(node.Id);
    public bool IsRepaired(KnowledgeNode node) => _repaired.Contains(node.Id);

    public IEnumerable<KnowledgeNode> Ancestors(KnowledgeNode node)
    {
        for (var parent = _parents.GetValueOrDefault(node.Id); parent != null && Nodes.TryGetValue(parent, out var ancestor);
             parent = _parents.GetValueOrDefault(ancestor.Id))
            yield return ancestor;
    }

    public IEnumerable<KnowledgeNode> Branch(KnowledgeNode node)
    {
        var stack = new Stack<KnowledgeNode>();
        stack.Push(node);
        while (stack.TryPop(out var current))
        {
            yield return current;
            foreach (var child in Children(current.Id).Reverse()) stack.Push(child);
        }
    }

    public bool InPendingGroup(KnowledgeNode node) => IsPending(node) || Ancestors(node).Any(IsPending);

    public bool CanMove(KnowledgeNode node, KnowledgeNode? parent)
    {
        if (parent == null) return true;
        // A repaired edge can be visible as pending. Validate against the original relationships.
        var visited = new HashSet<string>(StringComparer.Ordinal);
        for (var current = parent; current != null && visited.Add(current.Id);
             current = current.ParentId == null ? null : Nodes.GetValueOrDefault(current.ParentId))
            if (current.Id == node.Id) return false;
        return true;
    }

    public static void Position(KnowledgeNode node, KnowledgeNode? parent, string placement,
        IEnumerable<KnowledgeNode> siblings, string? afterId = null)
    {
        var ordered = siblings.Where(s => s.Id != node.Id).ToList();
        var index = afterId == null ? ordered.Count : ordered.FindIndex(s => s.Id == afterId) + 1;
        long? TryOrder()
        {
            var before = index == 0 ? 0 : ordered[index - 1].Order;
            if (index == ordered.Count)
                return before <= long.MaxValue - 1024 ? before + 1024 : null;
            var after = ordered[index].Order;
            return (decimal)after - before > 1 ? (long)(((decimal)before + after) / 2) : null;
        }
        var order = TryOrder();
        if (order == null)
        {
            for (var i = 0; i < ordered.Count; i++) ordered[i].Order = (i + 1L) * 1024;
            order = TryOrder();
        }
        node.ParentId = parent?.Id;
        node.Placement = placement;
        node.Order = order!.Value;
    }
}

internal sealed class KnowledgeHistory
{
    private const int MaxOperations = 32;
    private readonly List<List<Change>> _undo = [];
    private sealed record Change(KnowledgeNode? Before, KnowledgeNode? After, bool Text, bool Move)
    {
        public string Id => Before?.Id ?? After!.Id;
    }

    public bool CanUndo => _undo.Count != 0;

    public void Track(IEnumerable<KnowledgeNode> before, IEnumerable<KnowledgeNode> after)
    {
        var originals = before.ToDictionary(n => n.Id, StringComparer.Ordinal);
        var current = after.ToDictionary(n => n.Id, StringComparer.Ordinal);
        var changes = new List<Change>();
        foreach (var id in originals.Keys.Union(current.Keys))
        {
            var old = originals.GetValueOrDefault(id);
            var updated = current.GetValueOrDefault(id);
            var text = old == null || updated == null || !SameText(old, updated);
            var move = old == null || updated == null || !SameMove(old, updated);
            if (text || move) changes.Add(new Change(old, updated == null ? null : Copy(updated), text, move));
        }
        if (changes.Count == 0) return;
        _undo.Add(changes);
        if (_undo.Count > MaxOperations) _undo.RemoveAt(0);
    }

    public bool IsStale(PaperData paper)
    {
        if (!CanUndo) return false;
        var current = paper.KnowledgeNodes.ToDictionary(n => n.Id, StringComparer.Ordinal);
        var changes = _undo[^1];
        return changes.Any(change =>
        {
            var node = current.GetValueOrDefault(change.Id);
            if (node == null || change.After == null) return node != change.After;
            return (change.Text && (!SameVersion(node.TextVersion, change.After.TextVersion) || !SameText(node, change.After))) ||
                   (change.Move && (!SameVersion(node.MoveVersion, change.After.MoveVersion) || !SameMove(node, change.After))) ||
                   (change.Before == null && paper.KnowledgeNodes.Any(child => child.ParentId == node.Id &&
                       changes.All(c => c.Id != child.Id)));
        });
    }

    public bool Undo(AppController controller, PaperData paper)
    {
        if (!CanUndo || IsStale(paper)) return false;
        var changes = _undo[^1];
        if (!controller.CommitKnowledge(paper, () =>
        {
            var nodes = paper.KnowledgeNodes.ToDictionary(n => n.Id, StringComparer.Ordinal);
            var remapped = changes.Where(c => c.After == null)
                .ToDictionary(c => c.Id, _ => Guid.NewGuid().ToString(), StringComparer.Ordinal);
            foreach (var change in changes)
            {
                if (change.Before == null)
                {
                    paper.KnowledgeNodes.Remove(nodes[change.Id]);
                    continue;
                }

                var original = change.Before;
                if (change.After == null)
                {
                    var restored = Copy(original);
                    restored.Id = remapped[original.Id];
                    restored.TextVersion.Clear();
                    restored.MoveVersion.Clear();
                    paper.KnowledgeNodes.Add(restored);
                    nodes[change.Id] = restored;
                }
                var node = nodes[change.Id];
                if (change.Text) SetText(node, original);
                if (change.Move)
                {
                    SetMove(node, original);
                    if (node.ParentId != null && remapped.TryGetValue(node.ParentId, out var newParent))
                        node.ParentId = newParent;
                }
            }
        }, recordUndo: false)) return false;
        _undo.RemoveAt(_undo.Count - 1);
        RefreshEarlierVersions(paper, changes);
        return true;
    }

    private void RefreshEarlierVersions(PaperData paper, List<Change> undone)
    {
        var live = paper.KnowledgeNodes.ToDictionary(n => n.Id, StringComparer.Ordinal);
        foreach (var change in undone)
        {
            if (!live.TryGetValue(change.Id, out var node)) continue;
            var text = change.Text;
            var move = change.Move;
            foreach (var operation in _undo.AsEnumerable().Reverse())
            {
                var earlier = operation.Find(c => c.Id == change.Id);
                if (earlier?.After == null) continue;
                if (text && earlier.Text && SameText(earlier.After, node))
                {
                    earlier.After.TextVersion = new(node.TextVersion);
                    text = false;
                }
                if (move && earlier.Move && SameMove(earlier.After, node))
                {
                    earlier.After.MoveVersion = new(node.MoveVersion);
                    move = false;
                }
                if (!text && !move) break;
            }
        }
    }

    public static bool SameVersion(Dictionary<string, long> left, Dictionary<string, long> right) =>
        left.Count == right.Count && left.All(entry => right.TryGetValue(entry.Key, out var other) && other == entry.Value);

    public static bool SameText(KnowledgeNode left, KnowledgeNode right) =>
        left.Title == right.Title && left.Content == right.Content && left.Summary == right.Summary;
    public static bool SameMove(KnowledgeNode left, KnowledgeNode right) =>
        left.ParentId == right.ParentId && left.Placement == right.Placement && left.Order == right.Order;
    public static void SetText(KnowledgeNode node, KnowledgeNode source) =>
        (node.Title, node.Content, node.Summary) = (source.Title, source.Content, source.Summary);
    public static void SetMove(KnowledgeNode node, KnowledgeNode source) =>
        (node.ParentId, node.Placement, node.Order) = (source.ParentId, source.Placement, source.Order);

    public static KnowledgeNode Copy(KnowledgeNode source)
    {
        var node = new KnowledgeNode { Id = source.Id };
        RestoreExact(node, source);
        return node;
    }

    public static void RestoreExact(KnowledgeNode node, KnowledgeNode source)
    {
        SetText(node, source);
        SetMove(node, source);
        node.TextVersion = new(source.TextVersion, StringComparer.Ordinal);
        node.MoveVersion = new(source.MoveVersion, StringComparer.Ordinal);
        node.ExtraFields = source.ExtraFields == null ? null : new(source.ExtraFields, StringComparer.Ordinal);
        node.PresentSyncFields = source.PresentSyncFields == null ? null : new(source.PresentSyncFields, StringComparer.Ordinal);
    }
}
