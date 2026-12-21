using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;

namespace PaperTodo;

internal sealed partial class KnowledgePaperView
{
    private KnowledgeSearch SearchIndex => _searchIndex ??= new KnowledgeSearch(_paper, _tree);
    private string? _searchSelected;

    private void OpenSearch()
    {
        if (!_searching)
        {
            _searchCollapsed = new(_state.Collapsed, StringComparer.Ordinal);
            _searchMapCollapsed = new(_state.MapCollapsed, StringComparer.Ordinal);
            _searchFocus = _state.Focus;
            _searchTreeOffset = _state.TreeScroll;
            _searchOffset = 0;
            _searchSelected = null;
            _backToSearch = null;
        }
        _searching = true;
        DrawHeader();
        DrawBody();
        StartSearch();
        _query.Focus();
        _query.SelectAll();
    }

    private void CloseSearch()
    {
        _searching = false;
        _queryWork?.Cancel();
        DrawHeader();
        DrawBody();
    }

    private void ReturnToResults()
    {
        if (_searchCollapsed != null)
        {
            _state.Collapsed = new(_searchCollapsed, StringComparer.Ordinal);
            if (_searchMapCollapsed != null) _state.MapCollapsed = new(_searchMapCollapsed, StringComparer.Ordinal);
            _state.Focus = _searchFocus;
            _state.TreeScroll = _searchTreeOffset;
        }
        _searching = true;
        DrawHeader();
        DrawBody();
        StartSearch();
        _query.Focus();
    }

    private void LocateResult(string id)
    {
        _searchSelected = id;
        _searchOffset = ScrollOf(_results)?.VerticalOffset ?? 0;
        _backToSearch = Button("KnowledgeBackToResults", ReturnToResults);
        CloseSearch();
        Locate(id);
    }

    private async void StartSearch()
    {
        _queryWork?.Cancel();
        if (!_searching) return;
        var work = new CancellationTokenSource();
        _queryWork = work;
        var token = work.Token;
        var query = _query.Text;
        var selected = (_results.SelectedItem as ListBoxItem)?.Tag as KnowledgeSearch.Hit;
        var selectedId = selected?.Id ?? _searchSelected;
        var scroll = _searchOffset;
        var index = SearchIndex;
        var includeLiteral = _device.Preferences.Literal || _literalOnly;
        var includeSemantic = !_literalOnly && !string.IsNullOrWhiteSpace(query) && _device.Embeddings.Enabled;
        try
        {
            await Task.Delay(200, token);
            var literal = includeLiteral ? await Task.Run(() => index.Literal(query), token) : [];
            await Dispatcher.InvokeAsync(() => PresentResults(query, literal, selectedId, scroll), DispatcherPriority.Background, token);
            if (includeSemantic)
            {
                var semantic = await _device.Embeddings.SearchAsync(_paper.Id, query, token);
                if (semantic.Count > 0)
                    await Dispatcher.InvokeAsync(() => PresentResults(query, index.Fuse(query, literal, semantic),
                        ((_results.SelectedItem as ListBoxItem)?.Tag as KnowledgeSearch.Hit)?.Id ?? selectedId,
                        ScrollOf(_results)?.VerticalOffset ?? scroll), DispatcherPriority.Background, token);
            }
        }
        catch (OperationCanceledException) { }
        finally
        {
            if (!Dispatcher.HasShutdownStarted)
                await Dispatcher.InvokeAsync(() =>
                {
                    if (ReferenceEquals(_queryWork, work)) _queryWork = null;
                    work.Dispose();
                });
            else work.Dispose();
        }
    }

    private void PresentResults(string query, IReadOnlyList<KnowledgeSearch.Hit> hits, string? selected, double scroll)
    {
        _results.Items.Clear();
        if (hits.Count == 0)
        {
            if (!string.IsNullOrWhiteSpace(query))
            {
                var empty = new StackPanel();
                empty.Children.Add(Label(Strings.Get("KnowledgeNoResults"), true));
                empty.Children.Add(Button("KnowledgeUseQuery", () =>
                {
                    _input.Text = query;
                    CloseSearch();
                    _input.Focus();
                    _input.CaretIndex = _input.Text.Length;
                }));
                _results.Items.Add(new ListBoxItem { Content = empty, Focusable = false });
            }
            return;
        }
        foreach (var hit in hits)
        {
            var content = new StackPanel { Margin = new Thickness(4, 4, 2, 4) };
            if (!string.IsNullOrWhiteSpace(hit.Path)) content.Children.Add(Label(hit.Path, true));
            var excerpt = hit.Excerpt;
            if (!hit.Literal && hit.Path.Contains(excerpt, StringComparison.Ordinal) &&
                _tree.Nodes.TryGetValue(hit.Id, out var node))
                excerpt = LimitExcerpt(node.Text, 116);
            content.Children.Add(Label(string.IsNullOrWhiteSpace(excerpt) ? hit.Title : excerpt));
            var item = new ListBoxItem { Tag = hit, Content = content, IsSelected = hit.Id == selected };
            item.MouseLeftButtonUp += (_, _) => LocateResult(hit.Id);
            _results.Items.Add(item);
        }
        Dispatcher.BeginInvoke(() => ScrollOf(_results)?.ScrollToVerticalOffset(scroll), DispatcherPriority.Loaded);
    }

    private ContextMenu NodeMenu(KnowledgeNode node)
    {
        var menu = new ContextMenu();
        menu.Items.Add(Item("KnowledgeAddSibling", () =>
        {
            var parent = node.ParentId == null ? null : _tree.Nodes.GetValueOrDefault(node.ParentId);
            LockDestination(parent, node.Id);
        }));
        menu.Items.Add(Item("KnowledgeAddChild", () => LockDestination(node)));
        menu.Items.Add(Item("KnowledgeEdit", () => Edit(node)));
        menu.Items.Add(Item("KnowledgeMove", () => ChooseMove(node)));
        menu.Items.Add(Item("KnowledgeFocus", () => FocusBranch(node.Id)));
        if (_tree.Children(node.Id).Count > 0)
            menu.Items.Add(Item(_state.MapCollapsed.Contains(node.Id) ? "KnowledgeExpand" : "KnowledgeCollapse",
                () => ToggleMapNode(node.Id)));
        menu.Items.Add(Item("KnowledgeAiOrganize", () => OrganizeBranch(node)));
        if (_paper.KnowledgeConflicts.Any(c => c.NodeId == node.Id))
            menu.Items.Add(Item("KnowledgeConflicts", () => ShowConflicts(node)));
        menu.Items.Add(Item("KnowledgeDelete", () => DeleteNode(node)));
        return menu;
    }

    private void LockDestination(KnowledgeNode? node, string? after = null)
    {
        _destinationLocked = true;
        _destination = node?.Id;
        _after = after;
        DrawFooter();
        _input.Focus();
    }

    private void UnlockDestination()
    {
        _destinationLocked = false;
        _destination = null;
        _after = null;
        DrawFooter();
    }

    private IReadOnlyList<KnowledgeNode> Siblings(KnowledgeNode? parent, string placement) =>
        placement == KnowledgePlacements.Pending ? _tree.PendingNodes : _tree.Children(parent?.Id);

    private bool Commit(Action mutation, bool clearNotice = true)
    {
        if (!_controller.CommitKnowledge(_paper, mutation))
        {
            Notice(Strings.Get("KnowledgeSaveFailed"));
            return false;
        }
        if (clearNotice) Notice("");
        RefreshData();
        _controller.RefreshKnowledgeViews(_paper, this);
        return true;
    }

    private void Submit()
    {
        var original = _input.Text;
        if (string.IsNullOrWhiteSpace(original)) return;
        var locked = _destinationLocked;
        var preferences = _device.Preferences;
        var classify = !locked && preferences.AiEnabled && preferences.ConnectionVerified;
        var duplicate = preferences.Literal ? SearchIndex.Duplicate(original) : null;
        var candidates = preferences.Literal && !locked && !classify
            ? SearchIndex.Candidates(original, null, _tree) : [];
        var explicitMatches = !classify && !locked && preferences.AutomaticPlacement && preferences.Literal
            ? _tree.Nodes.Values.Where(node => !_tree.InPendingGroup(node) && KnowledgeSearch.IsExactInSource(original, node)).Take(2).ToArray()
            : [];
        var candidate = explicitMatches.Length == 1 && duplicate == null &&
                        !_paper.KnowledgeConflicts.Any(c => c.NodeId == explicitMatches[0].Id) ? explicitMatches[0] : null;
        var parent = locked ? (_destination == null ? null : _tree.Nodes.GetValueOrDefault(_destination)) : candidate;
        var placement = !locked && parent != null ? KnowledgePlacements.Auto : KnowledgePlacements.Manual;
        var node = new KnowledgeNode();
        node.SetText(original);
        if (!Commit(() =>
        {
            KnowledgeTree.Position(node, parent, placement, Siblings(parent, placement), _after);
            _paper.KnowledgeNodes.Add(node);
        })) return;
        _input.Clear();
        UnlockDestination();
        SetSelection(node.Id);
        if (_state.Mode == "tree" && (_state.Focus == null || _state.Focus == parent?.Id))
        {
            _state.Collapsed.Remove(parent?.Id ?? "");
            DrawBody();
            if (_treeList.SelectedItem != null) _treeList.ScrollIntoView(_treeList.SelectedItem);
        }
        if (classify)
        {
            if (KnowledgeAi.Sections(original).Length > 0)
                _ = RequestAiAsync([node], null);
            else
                _ = ClassifyRecordedNodeAsync(node);
        }
        else if (duplicate != null)
        {
            Notice(Strings.Get("KnowledgeDuplicate"), ("KnowledgeLocate", () => Locate(duplicate.Id)));
        }
        else if (placement == KnowledgePlacements.Auto)
        {
            Notice(Strings.Format("KnowledgePlaced", NodePath(parent!)), ("KnowledgeUndo", Undo));
        }
        else if (!locked && parent == null)
        {
            if (candidates.Count > 0) Suggest(node, candidates);
            if (_device.Embeddings.Enabled) _ = SuggestSemanticAsync(node);
        }
    }

    private void Suggest(KnowledgeNode node, IReadOnlyList<KnowledgeSearch.Hit> hits)
    {
        var recorded = KnowledgeHistory.Copy(node);
        var primary = hits[0];
        Notice(Strings.Format("KnowledgeSuggested", primary.Path + " › " + primary.Title),
            ("KnowledgeAccept", () =>
            {
                if (_tree.Nodes.TryGetValue(node.Id, out var source) && SameRecordedNode(recorded, source) &&
                    _tree.Nodes.TryGetValue(primary.Id, out var parent)) Move(source, parent);
            }),
            ("KnowledgeChoosePlace", () => ChooseMove(node, hits.Select(hit => hit.Id).ToArray())));
        _suggestedNodeId = node.Id;
    }

    private async Task SuggestSemanticAsync(KnowledgeNode source)
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(4));
        var recorded = KnowledgeHistory.Copy(source);
        try
        {
            var matches = await _device.Embeddings.SearchAsync(_paper.Id, source.Content, timeout.Token);
            if (matches.Count > 0 && (_status.Text.Length == 0 || _suggestedNodeId == source.Id) && _tree.Nodes.TryGetValue(source.Id, out var live) &&
                SameRecordedNode(recorded, live))
            {
                var literal = _device.Preferences.Literal ? SearchIndex.Literal(source.Content) : [];
                var hits = SearchIndex.Fuse(source.Content, literal, matches)
                    .Where(m => m.Id != source.Id && _tree.Nodes.TryGetValue(m.Id, out var candidate) && !_tree.InPendingGroup(candidate))
                    .OrderByDescending(hit => KnowledgeSearch.IsExactInSource(source.Content, _tree.Nodes[hit.Id])).Take(3).ToArray();
                if (hits.Length > 0) Suggest(live, hits);
            }
        }
        catch (OperationCanceledException) { }
    }

    private string NodePath(KnowledgeNode node, bool includeNode = true)
    {
        var path = _tree.Ancestors(node).Reverse().Select(n => n.DisplayText).Prepend(_controller.PaperTitleText(_paper));
        return string.Join(" › ", includeNode ? path.Append(node.DisplayText) : path);
    }

    private void ChooseMove(KnowledgeNode node, string[]? preferred = null)
    {
        var destinations = _tree.Nodes.Values.Where(parent => _tree.CanMove(node, parent))
            .OrderBy(n => preferred == null ? 0 : Array.IndexOf(preferred, n.Id) is var rank && rank >= 0 ? rank : int.MaxValue)
            .ThenBy(NodePathForSort, StringComparer.CurrentCulture).ToArray();
        var list = BranchList(310);
        list.Items.Add(new ListBoxItem { Content = _controller.PaperTitleText(_paper) });
        foreach (var parent in destinations) list.Items.Add(new ListBoxItem { Content = NodePath(parent), Tag = parent.Id });
        list.SelectedIndex = 0;
        ShowDialog("KnowledgeMove", list, "KnowledgeApply", () =>
        {
            if (!_tree.Nodes.TryGetValue(node.Id, out var current)) return false;
            var target = ((ListBoxItem?)list.SelectedItem)?.Tag as string;
            return target == null || _tree.Nodes.ContainsKey(target)
                ? Move(current, target == null ? null : _tree.Nodes[target])
                : false;
        });

        string NodePathForSort(KnowledgeNode item) => NodePath(item);
    }

    private bool Move(KnowledgeNode node, KnowledgeNode? target, string? after = null, string placement = KnowledgePlacements.Manual)
    {
        if (!_tree.CanMove(node, target))
        {
            Notice(Strings.Get("KnowledgeInvalidMove"));
            return false;
        }
        if (after == node.Id) return true;
        if (!Commit(() => KnowledgeTree.Position(node, target, placement, Siblings(target, placement), after)))
            return false;
        Locate(node.Id);
        return true;
    }

    private void Edit(KnowledgeNode node)
    {
        var original = KnowledgeHistory.Copy(node);
        var fields = new StackPanel();
        var body = Field(fields, "KnowledgeNodeText", node.Text, 7);
        ShowDialog("KnowledgeEdit", fields, "KnowledgeApply", () =>
        {
            if (!_paper.KnowledgeNodes.Contains(node) || !KnowledgeHistory.SameVersion(node.TextVersion, original.TextVersion))
            {
                DialogNotice("KnowledgeStale");
                return false;
            }
            return !string.IsNullOrWhiteSpace(body.Text) && Commit(() => node.SetText(body.Text));
        });
    }

    private void DeleteNode(KnowledgeNode node)
    {
        var branch = _tree.Branch(node).ToArray();
        var count = branch.Length;
        var fields = new StackPanel();
        fields.Children.Add(Label(Strings.Format("KnowledgeDeleteCount", count)));
        var keep = count > 1 ? Check(fields, "KnowledgePromote", false) : null;
        var versions = branch.Select(KnowledgeHistory.Copy).ToArray();
        ShowDialog("KnowledgeDelete", fields, "KnowledgeDelete", () =>
        {
            var now = _tree.Branch(node).ToArray();
            if (!now.SequenceEqual(branch) || versions.Where((v, i) =>
                !KnowledgeHistory.SameVersion(v.TextVersion, now[i].TextVersion) ||
                !KnowledgeHistory.SameVersion(v.MoveVersion, now[i].MoveVersion)).Any())
            {
                DialogNotice("KnowledgeStale");
                return false;
            }
            return Commit(() =>
            {
                if (keep?.IsChecked != true)
                {
                    var ids = branch.Select(item => item.Id).ToHashSet(StringComparer.Ordinal);
                    _paper.KnowledgeNodes.RemoveAll(item => ids.Contains(item.Id));
                    return;
                }
                var parent = _tree.IsPending(node) || node.ParentId == null ? null : _tree.Nodes.GetValueOrDefault(node.ParentId);
                var siblings = Siblings(parent, node.Placement).Where(s => s.Id != node.Id).ToList();
                foreach (var child in _tree.Children(node.Id))
                {
                    KnowledgeTree.Position(child, parent, _tree.IsPending(node) ? KnowledgePlacements.Pending : KnowledgePlacements.Manual, siblings);
                    siblings.Add(child);
                }
                _paper.KnowledgeNodes.Remove(node);
            });
        });
    }

    private void Undo()
    {
        if (_history.IsStale(_paper))
        {
            Notice(Strings.Get("KnowledgeUndoConflict"));
            return;
        }
        if (!_history.CanUndo) return;
        if (!_history.Undo(_controller, _paper))
        {
            Notice(Strings.Get("KnowledgeSaveFailed"));
            return;
        }
        Notice("");
        RefreshData();
        _controller.RefreshKnowledgeViews(_paper, this);
    }

    private void ShowConflicts(KnowledgeNode node)
    {
        var conflicts = _paper.KnowledgeConflicts.Where(conflict => conflict.NodeId == node.Id).ToArray();
        if (conflicts.Length == 0) return;
        var panel = new StackPanel();
        var kind = conflicts[0].Kind;
        var choices = conflicts.Where(conflict => conflict.Kind == kind).ToArray();
        var title = kind == "text" ? "KnowledgeTextConflict" : "KnowledgeMoveConflict";
        panel.Children.Add(Label(Strings.Get(title), true));
        var list = BranchList(360);
        foreach (var version in choices.Select(conflict => conflict.Candidate).Prepend(node))
        {
            var description = kind == "text" ? version.Text :
                version.ParentId == null ? _controller.PaperTitleText(_paper) : _tree.Nodes.TryGetValue(version.ParentId, out var target)
                    ? NodePath(target) : Strings.Get("KnowledgeRepair");
            list.Items.Add(new ListBoxItem { Content = Label(description), Tag = version });
        }
        list.SelectedIndex = 0;
        panel.Children.Add(list);
        ShowDialog("KnowledgeConflicts", panel, "KnowledgeApply", () =>
        {
            if (choices.Any(conflict => !_paper.KnowledgeConflicts.Contains(conflict)))
            {
                DialogNotice("KnowledgeStale");
                return false;
            }
            if (((ListBoxItem?)list.SelectedItem)?.Tag is not KnowledgeNode candidate) return false;
            var parent = candidate.ParentId == null ? null : _tree.Nodes.GetValueOrDefault(candidate.ParentId);
            if (kind != "text" && candidate.ParentId != null && (parent == null || !_tree.CanMove(node, parent)))
            {
                DialogNotice("KnowledgeInvalidMove");
                return false;
            }
            return Commit(() =>
            {
                if (kind == "text") KnowledgeHistory.SetText(node, candidate);
                else KnowledgeHistory.SetMove(node, candidate);
                _paper.KnowledgeConflicts.RemoveAll(conflict => conflict.NodeId == node.Id && conflict.Kind == kind);
            });
        });
    }

    private void ShowRecovery()
    {
        var records = _controller.State.SyncTombstones.Where(t => t.ParentPaperId == _paper.Id)
            .SelectMany(t => t.RecoveryNodes).ToArray();
        var panel = new StackPanel();
        var list = BranchList(370);
        list.SelectionMode = SelectionMode.Extended;
        foreach (var node in records) list.Items.Add(new ListBoxItem { Content = Label(node.Text), Tag = node });
        panel.Children.Add(list);
        ShowDialog("KnowledgeRecovery", panel, "KnowledgeRestore", () =>
        {
            var selected = list.SelectedItems.OfType<ListBoxItem>().Select(item => (KnowledgeNode)item.Tag)
                .DistinctBy(node => node.Id).ToArray();
            if (selected.Length == 0) return false;
            var mapping = selected.ToDictionary(node => node.Id, _ => Guid.NewGuid().ToString(), StringComparer.Ordinal);
            return Commit(() =>
            {
                foreach (var node in selected)
                {
                    var copy = KnowledgeHistory.Copy(node);
                    copy.Id = mapping[node.Id];
                    copy.TextVersion.Clear();
                    copy.MoveVersion.Clear();
                    copy.ParentId = node.ParentId != null ? mapping.GetValueOrDefault(node.ParentId) : null;
                    copy.Placement = copy.ParentId != null ? KnowledgePlacements.Manual : KnowledgePlacements.Pending;
                    _paper.KnowledgeNodes.Add(copy);
                }
            });
        });
    }

    private static TextBox Field(StackPanel fields, string key, string value, int lines)
    {
        var box = new TextBox
        {
            Text = value, AcceptsReturn = lines > 1, MinLines = lines, MaxLines = lines,
            TextWrapping = TextWrapping.Wrap, Padding = new Thickness(5), Margin = new Thickness(3, 1, 3, 7),
            Background = Theme.SurfaceBrush, Foreground = Theme.TextBrush, CaretBrush = Theme.TextBrush,
            BorderBrush = Theme.PaperBorderBrush, VerticalScrollBarVisibility = ScrollBarVisibility.Auto
        };
        System.Windows.Automation.AutomationProperties.SetName(box, Strings.Get(key));
        fields.Children.Add(Label(Strings.Get(key), true));
        fields.Children.Add(box);
        return box;
    }

    private void DialogNotice(string key)
    {
        var text = Strings.Get(key);
        if (_activeDialog?.Tag is TextBlock feedback)
        {
            feedback.Text = text;
            feedback.Visibility = Visibility.Visible;
        }
        else Notice(text);
    }

    private void ShowDialog(string title, UIElement body, string accept, Func<bool> apply)
    {
        if (TryRaiseDialog()) return;
        var window = CreateDialog(title, body);
        var shell = (DockPanel)window.Content;
        var actions = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 8, 0, 0) };
        actions.Children.Add(Button(accept, () => { if (apply()) window.Close(); }));
        actions.Children.Add(Button("KnowledgeCancel", window.Close));
        DockPanel.SetDock(actions, Dock.Bottom);
        shell.Children.Insert(0, actions);
        ShowOwnedDialog(window);
    }

    private Window? _activeDialog;

    internal bool TryRaiseDialog()
    {
        if (_activeDialog is not { IsVisible: true } window) return false;
        AppController.ForceWindowToFront(window);
        return true;
    }

    private void ShowOwnedDialog(Window window)
    {
        var owner = window.Owner;
        var ownerWasEnabled = owner?.IsEnabled == true;
        _activeDialog = window;
        window.Closed += (_, _) =>
        {
            if (ReferenceEquals(_activeDialog, window)) _activeDialog = null;
            if (ownerWasEnabled && owner != null) owner.IsEnabled = true;
        };
        // Keep the paper unavailable while editing, without disabling the separate capsule windows.
        window.Show();
        if (ownerWasEnabled && ReferenceEquals(_activeDialog, window) && owner != null) owner.IsEnabled = false;
        window.Activate();
    }

    private Window CreateDialog(string title, UIElement body)
    {
        var shell = new DockPanel { Margin = new Thickness(14) };
        var feedback = Label("");
        feedback.Visibility = Visibility.Collapsed;
        DockPanel.SetDock(feedback, Dock.Bottom);
        shell.Children.Add(feedback);
        shell.Children.Add(new ScrollViewer { Content = body, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            MaxHeight = Math.Min(590, SystemParameters.WorkArea.Height * 0.71) });
        var window = new Window
        {
            Title = Strings.Get(title), Owner = Window.GetWindow(this), Width = title == "KnowledgePreview" ? 620 : 475, MaxWidth = SystemParameters.WorkArea.Width,
            SizeToContent = SizeToContent.Height, WindowStartupLocation = WindowStartupLocation.CenterOwner, ShowInTaskbar = false,
            FontFamily = AppTypography.UiFontFamily, Content = shell,
            Tag = feedback
        };
        ApplyDialogTheme(window);
        return window;
    }

    private void ApplyDialogTheme(Window window)
    {
        const string weakTextKey = "KnowledgeDialogWeakText";
        var oldWeakText = window.Resources[weakTextKey] ?? Theme.WeakTextBrush;
        window.Background = Theme.PaperBrush;
        window.Foreground = Theme.TextBrush;
        window.Resources[weakTextKey] = Theme.WeakTextBrush;
        window.Resources[SystemColors.WindowBrushKey] = Theme.SurfaceBrush;
        window.Resources[SystemColors.ControlBrushKey] = Theme.SurfaceBrush;
        window.Resources[SystemColors.WindowTextBrushKey] = Theme.TextBrush;
        window.Resources[SystemColors.ControlTextBrushKey] = Theme.TextBrush;

        void Apply(DependencyObject node)
        {
            switch (node)
            {
                case ComboBox combo:
                    combo.Style = _controller.BuildSettingsComboBoxStyle();
                    combo.ItemContainerStyle = _controller.BuildSettingsComboBoxItemStyle();
                    break;
                case TextBox textBox:
                    textBox.Background = Theme.SurfaceBrush;
                    textBox.BorderBrush = Theme.PaperBorderBrush;
                    textBox.CaretBrush = Theme.TextBrush;
                    break;
                case PasswordBox password:
                    password.Background = Theme.SurfaceBrush;
                    password.BorderBrush = Theme.PaperBorderBrush;
                    password.CaretBrush = Theme.TextBrush;
                    break;
                case ListBox:
                case TreeView:
                    ((Control)node).Background = Theme.SurfaceBrush;
                    var resources = ((FrameworkElement)node).Resources;
                    resources[SystemColors.HighlightBrushKey] = Theme.SelectionBrush;
                    resources[SystemColors.HighlightTextBrushKey] = Theme.TextBrush;
                    resources[SystemColors.InactiveSelectionHighlightBrushKey] = Theme.SelectionBrush;
                    resources[SystemColors.InactiveSelectionHighlightTextBrushKey] = Theme.TextBrush;
                    break;
                case TextBlock text:
                    text.Foreground = ReferenceEquals(text.Foreground, oldWeakText) ? Theme.WeakTextBrush : Theme.TextBrush;
                    break;
                case Border border when border.Background != null:
                    border.Background = Theme.SurfaceBrush;
                    border.BorderBrush = Theme.PaperBorderBrush;
                    break;
                case Button button:
                    button.Style = AppUi.ButtonStyle();
                    break;
            }
            if (node is Control control) control.Foreground = Theme.TextBrush;
            foreach (var child in LogicalTreeHelper.GetChildren(node).OfType<DependencyObject>())
                Apply(child);
        }

        if (window.Content is DependencyObject content) Apply(content);
    }
}
