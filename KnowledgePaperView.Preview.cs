using System.Windows;
using System.Windows.Controls;

namespace PaperTodo;

internal sealed partial class KnowledgePaperView
{
    internal sealed record Proposal(KnowledgeTree Tree, Dictionary<KnowledgeAi.Operation, List<KnowledgeNode>> Outputs,
        HashSet<string> Removed);

    internal static Proposal? ProjectOrganization(PaperData paper, KnowledgeAi.Operation[] operations,
        Dictionary<string, string> sourceIds, string? branchId)
    {
        var projected = new PaperData { Type = PaperTypes.Knowledge, KnowledgeNodes = paper.KnowledgeNodes.Select(KnowledgeHistory.Copy).ToList() };
        var lookup = projected.KnowledgeNodes.ToDictionary(node => node.Id, StringComparer.Ordinal);
        var ids = new Dictionary<string, string>(sourceIds, StringComparer.Ordinal);
        var outputs = new Dictionary<KnowledgeAi.Operation, List<KnowledgeNode>>();
        foreach (var operation in operations)
        {
            outputs[operation] = [];
            if (operation.Results[0].Id is not { } alias) continue;
            var created = new KnowledgeNode();
            ids.Add(alias, created.Id);
            lookup.Add(created.Id, created);
        }
        var removed = operations.Where(op => op.Kind is "merge" or "split").SelectMany(op => op.Sources)
            .Select(id => ids[id]).ToHashSet(StringComparer.Ordinal);
        projected.KnowledgeNodes.RemoveAll(node => removed.Contains(node.Id));
        var moved = new List<KnowledgeNode>();
        foreach (var operation in operations)
        foreach (var result in operation.Results)
        {
            var edit = operation.Kind is "modify" or "move";
            var node = edit ? lookup[ids[operation.Sources[0]]] :
                result.Id == null ? new KnowledgeNode() : lookup[ids[result.Id]];
            outputs[operation].Add(node);
            if (result.Text != null) node.SetText(result.Text.Trim());
            if (operation.Kind != "modify" || result.Parent != null)
            {
                var parentId = branchId;
                if (result.Parent != null && !ids.TryGetValue(result.Parent, out parentId)) return null;
                if (parentId != null && removed.Contains(parentId)) return null;
                var siblings = projected.KnowledgeNodes.Where(item => item.ParentId == parentId &&
                    item.Placement != KnowledgePlacements.Pending).OrderBy(item => item.Order).ThenBy(item => item.Id, StringComparer.Ordinal);
                KnowledgeTree.Position(node, parentId == null ? null : lookup[parentId], KnowledgePlacements.Manual, siblings);
                moved.Add(node);
            }
            if (!edit) projected.KnowledgeNodes.Add(node);
        }
        var tree = new KnowledgeTree(projected);
        if (moved.Any(node => tree.IsRepaired(node) || node.ParentId != null && !tree.CanMove(node, tree.Nodes[node.ParentId])))
            return null;
        return new Proposal(tree, outputs, removed);
    }

    private bool ApplyOrganization(Proposal proposal)
    {
        return Commit(() =>
        {
            _paper.KnowledgeNodes.RemoveAll(node => proposal.Removed.Contains(node.Id));
            foreach (var updated in proposal.Tree.Nodes.Values)
            {
                if (_tree.Nodes.TryGetValue(updated.Id, out var active))
                {
                    KnowledgeHistory.SetText(active, updated);
                    KnowledgeHistory.SetMove(active, updated);
                }
                else _paper.KnowledgeNodes.Add(updated);
            }
        });
    }

    private void ShowOrganizationPreview(KnowledgeAi.Operation[] operations, Dictionary<string, string> ids,
        string? branchId, Func<bool> isStale)
    {
        var full = ProjectOrganization(_paper, operations, ids, branchId);
        if (full == null) { Notice(Strings.Get("KnowledgeInvalidProposal")); return; }
        var fields = new StackPanel();
        var boxes = new Dictionary<KnowledgeAi.Operation, CheckBox>();
        var headings = new Dictionary<string, CheckBox>();
        var rows = new List<Action<Proposal>>();
        var root = _controller.PaperTitleText(_paper);
        foreach (var op in operations.OrderBy(op => op.Results[0].Id == null))
        {
            var card = new StackPanel();
            fields.Children.Add(new Border
            {
                Child = card, Padding = new Thickness(12, 9, 12, 10), Margin = new Thickness(1, 1, 6, 8),
                BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(7),
                Background = Theme.SurfaceBrush, BorderBrush = Theme.PaperBorderBrush
            });
            var check = Check(card, op.Kind switch
            {
                "modify" => "KnowledgeOpModify", "move" => "KnowledgeOpMove",
                "merge" => "KnowledgeOpMerge", "split" => "KnowledgeOpSplit", _ => "KnowledgeOpAdd"
            }, true);
            check.FontWeight = FontWeights.SemiBold;
            boxes.Add(op, check);
            if (op.Results[0].Id is { } alias) headings.Add(alias, check);
            var detail = new StackPanel { Margin = new Thickness(18, 0, 0, 0) };
            card.Children.Add(detail);
            var paths = new List<TextBlock>();
            foreach (var node in full.Outputs[op])
            {
                var path = Label("", true);
                paths.Add(path);
                detail.Children.Add(path);
                var text = Label(node.Text);
                text.FontSize = 14;
                text.Margin = new Thickness(3, 1, 3, 5);
                detail.Children.Add(text);
            }
            if (op.Kind is "modify" or "merge" or "split")
            {
                var originals = new StackPanel();
                foreach (var source in op.Sources)
                {
                    var node = _tree.Nodes[ids[source]];
                    originals.Children.Add(Label(NodePath(node, false), true));
                    originals.Children.Add(Label(node.Text));
                }
                detail.Children.Add(new Expander
                {
                    Header = Strings.Get("KnowledgeOriginal"), Content = originals,
                    Foreground = Theme.TextBrush, Margin = new Thickness(3, 4, 3, 0)
                });
            }
            var hint = Label(Strings.Get("KnowledgeRequiresParent"));
            card.Children.Add(hint);
            rows.Add(plan =>
            {
                detail.Opacity = check.IsChecked == true ? 1 : 0.65;
                hint.Visibility = check.IsEnabled ? Visibility.Collapsed : Visibility.Visible;
                var preview = plan.Outputs.ContainsKey(op) ? plan : full;
                for (var i = 0; i < paths.Count; i++)
                {
                    var node = preview.Outputs[op][i];
                    var path = string.Join(" › ", preview.Tree.Ancestors(node).Reverse().Select(n => n.DisplayText).Prepend(root));
                    paths[i].Text = op.Kind == "move"
                        ? Strings.Format("KnowledgeBeforeAfter", NodePath(_tree.Nodes[ids[op.Sources[0]]], false), path)
                        : $"{Strings.Get("KnowledgeProposedDestination")}  ·  {path}";
                }
            });
            check.Click += (_, _) => RefreshSelection();
        }

        Proposal? selected = full;
        void RefreshSelection()
        {
            if (isStale()) { DialogNotice("KnowledgeStale"); return; }
            // Propagate missing prerequisites even when a child precedes its parent in the response.
            bool changed;
            do
            {
                changed = false;
                foreach (var (op, box) in boxes)
                {
                    box.IsEnabled = !op.Results.Any(r => r.Parent != null &&
                        headings.TryGetValue(r.Parent, out var parent) && parent.IsChecked != true);
                    if (box.IsEnabled || box.IsChecked != true) continue;
                    box.IsChecked = false;
                    changed = true;
                }
            } while (changed);
            var chosen = operations.Where(op => boxes[op].IsChecked == true).ToArray();
            selected = chosen.Length == operations.Length ? full : ProjectOrganization(_paper, chosen, ids, branchId);
            foreach (var update in rows) update(selected ?? full);
        }
        RefreshSelection();
        ShowDialog("KnowledgePreview", fields, "KnowledgeApplySelected", () =>
        {
            if (isStale()) { DialogNotice("KnowledgeStale"); return false; }
            if (selected == null) { DialogNotice("KnowledgeInvalidProposal"); return false; }
            if (selected.Outputs.Count == 0) { DialogNotice("KnowledgeSelectChange"); return false; }
            return ApplyOrganization(selected);
        });
    }
}
