using System.Collections.ObjectModel;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using System.Windows.Data;

namespace PaperTodo;

internal sealed partial class KnowledgePaperView : Grid
{
    private readonly AppController _controller;
    private readonly PaperData _paper;
    private readonly KnowledgeDevice _device;
    private readonly KnowledgeViewState _state;
    private readonly KnowledgeHistory _history;
    private readonly StackPanel _header = new();
    private readonly ContentControl _body = new();
    private readonly StackPanel _footer = new();
    private readonly WrapPanel _suggestions = new();
    private readonly TextBlock _status = new() { TextWrapping = TextWrapping.Wrap };
    private readonly TextBox _input = new() { AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, MaxHeight = 105, MinHeight = 32 };
    private readonly TextBox _query = new();
    private readonly ListBox _treeList = NewList();
    private readonly ListBox _results = NewList();
    private readonly DispatcherTimer _saveView;
    private readonly DispatcherTimer _progress;
    private KnowledgeTree _tree;
    private KnowledgeSearch? _searchIndex;
    private KnowledgeMapView? _map;
    private CancellationTokenSource? _queryWork;
    private bool _searching;
    private bool _literalOnly;
    private bool _refreshing;
    private bool _imeComposition;
    private HashSet<string>? _searchCollapsed;
    private HashSet<string>? _searchMapCollapsed;
    private string? _searchFocus;
    private double _searchOffset;
    private double _searchTreeOffset;
    private bool _destinationLocked;
    private string? _destination;
    private string? _after;
    private string? _suggestedNodeId;
    private (Point Start, string Id)? _drag;
    private Button? _undoButton;
    private Button? _backToSearch;
    private const string OwnDragFormat = "PaperTodo.KnowledgeNode";

    private sealed record Row(KnowledgePaperView Owner, KnowledgeNode? Node, int Depth, bool Group);
    public KnownSelection Selection => new(_state.Selected, _state.Focus);
    internal sealed record KnownSelection(string? SelectedId, string? FocusId);

    public KnowledgePaperView(AppController controller, PaperData paper)
    {
        _controller = controller;
        _paper = paper;
        _device = controller.KnowledgeDevice;
        _state = _device.View(paper.Id);
        _history = controller.KnowledgeHistoryFor(paper);
        _tree = new KnowledgeTree(paper);

        Margin = new Thickness(8, 5, 8, 7);
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        RowDefinitions.Add(new RowDefinition());
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        Add(this, _header, 0);
        Add(this, _body, 1);
        Add(this, _footer, 2);
        _treeList.ItemTemplate = new DataTemplate { VisualTree = new FrameworkElementFactory(typeof(KnowledgeRowVisual)) };
        _treeList.SelectionChanged += (_, _) =>
        {
            if (!_refreshing && _treeList.SelectedItem is Row { Node: { } node } row)
            {
                ExpandTreeRow(row);
                SetSelection(node.Id);
            }
        };
        _treeList.AddHandler(ScrollViewer.ScrollChangedEvent, new ScrollChangedEventHandler((_, e) =>
        {
            if (_refreshing || _searching || _state.Mode != "tree" || e.VerticalChange == 0) return;
            _state.TreeScroll = e.VerticalOffset;
            ScheduleViewSave();
        }));
        _results.AddHandler(ScrollViewer.ScrollChangedEvent, new ScrollChangedEventHandler((_, e) =>
        {
            if (_searching && e.VerticalChange != 0) _searchOffset = e.VerticalOffset;
        }));
        _results.KeyDown += (_, e) =>
        {
            if (e.Key == Key.Enter && ((_results.SelectedItem as ListBoxItem)?.Tag is KnowledgeSearch.Hit hit))
            {
                LocateResult(hit.Id);
                e.Handled = true;
            }
        };
        _query.TextChanged += (_, _) => StartSearch();
        AutomationProperties.SetName(_query, Strings.Get("KnowledgeSearch"));
        TextCompositionManager.AddPreviewTextInputStartHandler(_input, (_, _) => _imeComposition = true);
        TextCompositionManager.AddPreviewTextInputUpdateHandler(_input, (_, _) => _imeComposition = true);
        TextCompositionManager.AddPreviewTextInputHandler(_input, (_, _) =>
            Dispatcher.BeginInvoke(() => _imeComposition = false, DispatcherPriority.Input));
        _input.LostKeyboardFocus += (_, _) => _imeComposition = false;
        _input.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == Key.Enter && Keyboard.Modifiers == ModifierKeys.None && !_imeComposition)
            {
                e.Handled = true;
                Submit();
            }
        };
        AutomationProperties.SetName(_input, Strings.Get("KnowledgeRecord"));
        PreviewKeyDown += (_, e) =>
        {
            if (Keyboard.FocusedElement is TextBox { Tag: KnowledgeNode }) return;
            if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.F)
            {
                OpenSearch();
                e.Handled = true;
            }
            else if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.Z &&
                Keyboard.FocusedElement is not TextBox { CanUndo: true })
            {
                Undo();
                e.Handled = true;
            }
            else if (e.Key == Key.Escape && _searching)
            {
                CloseSearch();
                e.Handled = true;
            }
        };
        _saveView = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(250) };
        _saveView.Tick += (_, _) =>
        {
            _saveView.Stop();
            _device.Save();
        };
        _progress = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        _progress.Tick += (_, _) => ShowIndexProgress();
        Loaded += (_, _) =>
        {
            _progress.Start();
            RefreshData();
        };
        Unloaded += (_, _) =>
        {
            _progress.Stop();
            _saveView.Stop();
            _queryWork?.Cancel();
            _device.Save();
        };
        RefreshTheme();
    }

    private static ListBox NewList()
    {
        var list = new ListBox { Padding = new Thickness(0), BorderThickness = new Thickness(0) };
        VirtualizingPanel.SetIsVirtualizing(list, true);
        VirtualizingPanel.SetVirtualizationMode(list, VirtualizationMode.Recycling);
        ScrollViewer.SetCanContentScroll(list, true);
        ScrollViewer.SetHorizontalScrollBarVisibility(list, ScrollBarVisibility.Disabled);
        return list;
    }

    private static void Add(Grid parent, UIElement child, int row)
    {
        SetRow(child, row);
        parent.Children.Add(child);
    }

    private static ScrollViewer? ScrollOf(DependencyObject? parent)
    {
        if (parent == null || parent is ScrollViewer) return parent as ScrollViewer;
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(parent); i++)
            if (ScrollOf(VisualTreeHelper.GetChild(parent, i)) is { } scroll) return scroll;
        return null;
    }

    public void RefreshTheme()
    {
        if (_activeDialog is { } dialog) ApplyDialogTheme(dialog);
        ForegroundOfLists();
        foreach (var box in new[] { _input, _query })
        {
            box.Foreground = Theme.TextBrush;
            box.Background = Theme.SurfaceBrush;
            box.BorderBrush = Theme.PaperBorderBrush;
            box.CaretBrush = Theme.TextBrush;
            box.Padding = new Thickness(6, 3, 6, 3);
        }
        _status.Foreground = Theme.WeakTextBrush;
        DrawHeader();
        DrawFooter();
        DrawBody();
    }

    private void ForegroundOfLists()
    {
        foreach (var list in new[] { _treeList, _results })
        {
            list.Foreground = Theme.TextBrush;
            list.Background = Brushes.Transparent;
            var style = new Style(typeof(ListBoxItem));
            style.Setters.Add(new Setter(Control.ForegroundProperty, Theme.TextBrush));
            style.Setters.Add(new Setter(Control.PaddingProperty, new Thickness(0)));
            style.Setters.Add(new Setter(Control.HorizontalContentAlignmentProperty, HorizontalAlignment.Stretch));
            var selected = new Trigger { Property = ListBoxItem.IsSelectedProperty, Value = true };
            selected.Setters.Add(new Setter(Control.BackgroundProperty, Theme.SurfaceBrush));
            var template = new FrameworkElementFactory(typeof(Border));
            template.SetBinding(Border.BackgroundProperty, new Binding(nameof(Control.Background)) { RelativeSource = RelativeSource.TemplatedParent });
            var content = new FrameworkElementFactory(typeof(ContentPresenter));
            content.SetValue(ContentPresenter.HorizontalAlignmentProperty, HorizontalAlignment.Stretch);
            template.AppendChild(content);
            style.Setters.Add(new Setter(Control.TemplateProperty, new ControlTemplate(typeof(ListBoxItem)) { VisualTree = template }));
            style.Triggers.Add(selected);
            list.ItemContainerStyle = style;
        }
    }

    public void RefreshData()
    {
        var queryFocused = _query.IsKeyboardFocusWithin;
        var treeFocused = _treeList.IsKeyboardFocusWithin;
        var queryStart = _query.SelectionStart;
        var queryLength = _query.SelectionLength;
        _tree = new KnowledgeTree(_paper);
        _searchIndex = _device.Embeddings.Enabled || _searching ? new KnowledgeSearch(_paper, _tree) : null;
        if (_searchIndex != null) _device.Embeddings.Index(_paper.Id, _searchIndex);
        if (_state.Selected != null && !_tree.Nodes.ContainsKey(_state.Selected)) _state.Selected = null;
        if (_state.Focus != null && !_tree.Nodes.ContainsKey(_state.Focus)) _state.Focus = null;
        if (_destination != null && !_tree.Nodes.ContainsKey(_destination))
        {
            _destination = null;
            _destinationLocked = false;
            _after = null;
        }
        DrawHeader();
        DrawFooter();
        DrawBody();
        if (queryFocused && _searching)
        {
            _query.Focus();
            _query.Select(queryStart, queryLength);
        }
        else if (treeFocused && _body.Content == _treeList)
        {
            if (_treeList.SelectedItem is { } item && _treeList.ItemContainerGenerator.ContainerFromItem(item) is ListBoxItem row) row.Focus();
            else _treeList.Focus();
        }
        if (_searching) StartSearch();
    }

    public void Locate(string id)
    {
        if (!_tree.Nodes.TryGetValue(id, out var node)) return;
        _state.Focus = null;
        foreach (var parent in _tree.Ancestors(node))
        {
            _state.Collapsed.Remove(parent.Id);
            _state.MapCollapsed.Remove(parent.Id);
        }
        if (_tree.InPendingGroup(node)) _state.Collapsed.Remove("");
        _state.Selected = id;
        ScheduleViewSave();
        DrawHeader();
        DrawBody();
        if (_state.Mode == "map") _map?.Center(id);
        else if (_treeList.SelectedItem != null) _treeList.ScrollIntoView(_treeList.SelectedItem);
    }

    private void DrawHeader()
    {
        _header.Children.Clear();
        var line = new WrapPanel();
        line.Children.Add(Button("KnowledgeSearch", OpenSearch));
        line.Children.Add(Button(_state.Mode == "map" ? "KnowledgeTree" : "KnowledgeMap", () =>
        {
            _state.Mode = _state.Mode == "map" ? "tree" : "map";
            _searching = false;
            _queryWork?.Cancel();
            ScheduleViewSave();
            DrawHeader();
            DrawBody();
        }));
        _undoButton = Button("KnowledgeUndo", Undo);
        _undoButton.IsEnabled = _history.CanUndo;
        line.Children.Add(_undoButton);
        var more = Button("KnowledgeMore", () => { });
        more.Content = "⋯";
        more.Click += (_, _) =>
        {
            var menu = new ContextMenu { PlacementTarget = more, Placement = PlacementMode.Bottom };
            menu.Items.Add(Item("KnowledgeSettings", ShowSettings));
            menu.Items.Add(Item("KnowledgeAddRoot", () => LockDestination(null)));
            menu.Items.Add(Item("KnowledgeAiOrganize", OrganizeSelected));
            if (_controller.State.SyncTombstones.Any(t => t.ParentPaperId == _paper.Id && t.RecoveryNodes.Count > 0))
                menu.Items.Add(Item("KnowledgeRecovery", ShowRecovery));
            more.ContextMenu = menu;
            menu.IsOpen = true;
        };
        line.Children.Add(more);

        if (!_searching && _backToSearch != null) line.Children.Add(_backToSearch = Button("KnowledgeBackToResults", ReturnToResults));
        _header.Children.Add(line);
        if (_searching)
        {
            if (_query.Parent is DockPanel former) former.Children.Remove(_query);
            var queryLine = new DockPanel { Margin = new Thickness(0, 1, 0, 4) };
            var close = Button("KnowledgeReturn", CloseSearch);
            DockPanel.SetDock(close, Dock.Right);
            queryLine.Children.Add(close);
            queryLine.Children.Add(_query);
            _header.Children.Add(queryLine);
            var only = new CheckBox
            {
                Content = Strings.Get("KnowledgeTextOnly"), IsChecked = _literalOnly,
                Foreground = Theme.TextBrush, Margin = new Thickness(3, 0, 0, 4)
            };
            only.Click += (_, _) => { _literalOnly = only.IsChecked == true; StartSearch(); };
            _header.Children.Add(only);
        }
        else if (_state.Focus != null && _tree.Nodes.TryGetValue(_state.Focus, out var focus))
        {
            var path = new WrapPanel();
            path.Children.Add(TextButton(_controller.PaperTitleText(_paper), () => FocusBranch(null)));
            foreach (var ancestor in _tree.Ancestors(focus).Reverse().Append(focus))
                path.Children.Add(TextButton("› " + ancestor.DisplayText, () => FocusBranch(ancestor.Id)));
            _header.Children.Add(path);
        }
        if (!_searching && _state.Mode == "map")
        {
            var tools = new WrapPanel();
            tools.Children.Add(Button("KnowledgeFit", () => _map?.Fit()));
            tools.Children.Add(TextButton("−", () => _map?.ZoomBy(0.85), "KnowledgeZoomOut"));
            tools.Children.Add(TextButton("+", () => _map?.ZoomBy(1.18), "KnowledgeZoomIn"));
            tools.Children.Add(Button("KnowledgeLocate", () => _map?.Center(_state.Selected)));
            _header.Children.Add(tools);
        }
    }

    private void DrawFooter()
    {
        var focused = _input.IsKeyboardFocusWithin;
        _footer.Children.Clear();
        if (_destinationLocked)
        {
            var destination = new WrapPanel();
            destination.Children.Add(Label(Strings.Format("KnowledgeDestination", _destination == null
                ? _controller.PaperTitleText(_paper) : _tree.Nodes.GetValueOrDefault(_destination)?.DisplayText ?? ""), true));
            destination.Children.Add(Button("KnowledgeCancel", UnlockDestination));
            _footer.Children.Add(destination);
        }
        _footer.Children.Add(_suggestions);
        _footer.Children.Add(_status);
        var line = new DockPanel { Margin = new Thickness(0, 4, 0, 0) };
        var send = Button("KnowledgeSend", Submit);
        DockPanel.SetDock(send, Dock.Right);
        line.Children.Add(send);
        var editor = new Grid();
        if (_input.Parent is Panel parent) parent.Children.Remove(_input);
        editor.Children.Add(_input);
        var placeholder = Label(Strings.Get("KnowledgeRecord"), weak: true);
        placeholder.IsHitTestVisible = false;
        placeholder.Margin = new Thickness(8, 5, 6, 3);
        placeholder.VerticalAlignment = VerticalAlignment.Top;
        placeholder.SetBinding(VisibilityProperty, new Binding(nameof(TextBox.Text))
        {
            Source = _input, Converter = EmptyTextVisibility.Instance
        });
        editor.Children.Add(placeholder);
        line.Children.Add(editor);
        _footer.Children.Add(line);
        if (focused) _input.Focus();
    }

    private void DrawBody()
    {
        if (_searching)
        {
            _body.Content = _results;
            return;
        }
        if (_state.Mode == "map")
        {
            if (_map == null)
                _map = new KnowledgeMapView(_state, _paper, ScheduleViewSave, SetSelection, ToggleMapNode, NodeMenu);
            _map.Update(_tree, _controller.PaperTitleText(_paper));
            _body.Content = _map;
            return;
        }
        _body.Content = _treeList;
        var rows = new List<Row>();
        if (_state.Focus != null && _tree.Nodes.TryGetValue(_state.Focus, out var focus))
            AppendRows(rows, [focus], 0);
        else
        {
            if (_tree.PendingNodes.Count > 0)
            {
                rows.Add(new Row(this, null, 0, true));
                if (!_state.Collapsed.Contains("")) AppendRows(rows, _tree.PendingNodes, 1);
            }
            AppendRows(rows, _tree.Children(null), 0);
        }
        _refreshing = true;
        try
        {
            _treeList.ItemsSource = new ObservableCollection<Row>(rows);
            _treeList.SelectedItem = rows.FirstOrDefault(r => r.Node?.Id == _state.Selected && r.Node != null);
        }
        finally { _refreshing = false; }
        if (rows.Count == 0)
        {
            _body.Content = Label(Strings.Get("KnowledgeEmpty"), true);
        }
        var offset = _state.TreeScroll;
        Dispatcher.BeginInvoke(() =>
        {
            if (!_searching && _state.Mode == "tree") ScrollOf(_treeList)?.ScrollToVerticalOffset(offset);
        }, DispatcherPriority.Loaded);
    }

    private void AppendRows(List<Row> rows, IReadOnlyList<KnowledgeNode> roots, int depth)
    {
        var stack = new Stack<(KnowledgeNode Node, int Depth)>(roots.Reverse().Select(root => (root, depth)));
        while (stack.TryPop(out var row))
        {
            rows.Add(new Row(this, row.Node, row.Depth, false));
            if (_state.Collapsed.Contains(row.Node.Id)) continue;
            foreach (var child in _tree.Children(row.Node.Id).Reverse()) stack.Push((child, row.Depth + 1));
        }
    }

    private void ExpandTreeRow(Row row)
    {
        if (row.Node == null || !_state.Collapsed.Contains(row.Node.Id) ||
            _treeList.ItemsSource is not ObservableCollection<Row> rows) return;
        var children = _tree.Children(row.Node.Id);
        var index = rows.IndexOf(row);
        if (children.Count == 0 || index < 0) return;

        _state.Collapsed.Remove(row.Node.Id);
        var added = new List<Row>();
        AppendRows(added, children, row.Depth + 1);
        foreach (var child in added) rows.Insert(++index, child);
        if (_treeList.ItemContainerGenerator.ContainerFromItem(row) is ListBoxItem item)
            FindRow(item)?.ShowDisclosure(expanded: true);
        ScheduleViewSave();
    }

    private void SetSelection(string? id)
    {
        if (_state.Selected == id) return;
        var old = _state.Selected;
        _state.Selected = id;
        ScheduleViewSave();
        if (_state.Mode == "map") _map?.InvalidateVisual();
        else
        {
            foreach (var row in _treeList.Items.OfType<Row>().Where(r => r.Node?.Id == old || r.Node?.Id == id))
                if (_treeList.ItemContainerGenerator.ContainerFromItem(row) is ListBoxItem item &&
                    FindRow(item) is { } visual) visual.Render(row);
        }
    }

    private static KnowledgeRowVisual? FindRow(DependencyObject parent)
    {
        if (parent is KnowledgeRowVisual row) return row;
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(parent); i++)
            if (FindRow(VisualTreeHelper.GetChild(parent, i)) is { } found) return found;
        return null;
    }

    private void FocusBranch(string? id)
    {
        _state.Focus = id;
        _state.TreeScroll = 0;
        ScheduleViewSave();
        DrawHeader();
        DrawBody();
        if (_state.Mode == "map") _map?.Center(id);
    }

    private void ToggleBranch(HashSet<string> collapsed, string id, string pendingId)
    {
        if (collapsed.Remove(id)) return;
        collapsed.Add(id);
        var roots = id == pendingId ? _tree.PendingNodes :
            _tree.Nodes.TryGetValue(id, out var node) ? new[] { node } : Array.Empty<KnowledgeNode>();
        foreach (var branch in roots)
            foreach (var descendant in _tree.Branch(branch))
                if (_tree.Children(descendant.Id).Count > 0)
                    collapsed.Add(descendant.Id);
    }

    private void Toggle(string id)
    {
        ToggleBranch(_state.Collapsed, id, "");
        ScheduleViewSave();
        DrawBody();
    }

    private void ToggleMapNode(string id)
    {
        ToggleBranch(_state.MapCollapsed, id, "\0");
        ScheduleViewSave();
        DrawBody();
    }

    private void ScheduleViewSave()
    {
        _saveView.Stop();
        _saveView.Start();
    }

    private void ShowIndexProgress()
    {
        if (!_device.Preferences.Semantic || !_device.Embeddings.Installed) return;
        if (_device.Embeddings.Failed && _status.Text.Length == 0)
            Notice(Strings.Get("KnowledgeModelFallback"), ("KnowledgeRetry", RetryModel));
        else if (_status.Text.Length == 0 && _device.Embeddings.Progress(_paper.Id) is var progress && progress.Indexed < progress.Total)
            _status.Text = Strings.Format("KnowledgeIndexProgress", progress.Indexed, progress.Total);
        else if (_status.Tag is int && _device.Embeddings.Progress(_paper.Id) is var updated)
            _status.Text = updated.Indexed < updated.Total ? Strings.Format("KnowledgeIndexProgress", updated.Indexed, updated.Total) : "";
        if (_status.Text == Strings.Format("KnowledgeIndexProgress", _device.Embeddings.Progress(_paper.Id).Indexed,
            _device.Embeddings.Progress(_paper.Id).Total)) _status.Tag = 1;
    }

    private void RetryModel()
    {
        _device.Embeddings.TryAgain();
        Notice("");
        RefreshData();
    }

    private static Button Button(string key, Action click) => TextButton(Strings.Get(key), click, key);
    private static Button TextButton(string text, Action click, string? accessible = null)
    {
        var button = new Button { Content = text, Style = AppUi.ButtonStyle(), Padding = new Thickness(6, 2, 6, 2), FontSize = 12,
            Margin = new Thickness(0, 0, 3, 3) };
        AutomationProperties.SetName(button, accessible == null ? text : Strings.Get(accessible));
        button.Click += (_, _) => click();
        return button;
    }

    private static MenuItem Item(string key, Action click)
    {
        var menu = new MenuItem { Header = Strings.Get(key) };
        menu.Click += (_, _) => click();
        return menu;
    }

    private static TextBlock Label(string value, bool weak = false) => new()
    {
        Text = value, TextWrapping = TextWrapping.Wrap, Foreground = weak ? Theme.WeakTextBrush : Theme.TextBrush,
        Margin = new Thickness(3, 2, 3, 2), FontSize = 12
    };

    private void Notice(string text, params (string Key, Action Click)[] actions)
    {
        _status.Text = text;
        _status.Tag = null;
        _suggestedNodeId = null;
        _suggestions.Children.Clear();
        foreach (var (key, click) in actions) _suggestions.Children.Add(Button(key, click));
    }

    private sealed class EmptyTextVisibility : IValueConverter
    {
        public static readonly EmptyTextVisibility Instance = new();
        public object Convert(object value, Type targetType, object parameter, System.Globalization.CultureInfo culture) =>
            value is string { Length: 0 } ? Visibility.Visible : Visibility.Collapsed;
        public object ConvertBack(object value, Type targetType, object parameter, System.Globalization.CultureInfo culture) =>
            Binding.DoNothing;
    }

    private sealed class KnowledgeRowVisual : StackPanel
    {
        private static void BeginInlineEdit(KnowledgePaperView owner, KnowledgeNode node, DockPanel line, TextBlock text)
        {
            owner._drag = null;
            var original = KnowledgeHistory.Copy(node);
            var editor = new TextBox
            {
                Tag = node, Text = node.Text, AcceptsReturn = true, TextWrapping = TextWrapping.Wrap,
                Padding = new Thickness(2), Margin = new Thickness(1), FontSize = text.FontSize,
                Background = Theme.SurfaceBrush, Foreground = Theme.TextBrush, CaretBrush = Theme.TextBrush,
                BorderBrush = Theme.ActiveBrush, MaxLines = 12, VerticalScrollBarVisibility = ScrollBarVisibility.Auto
            };
            AutomationProperties.SetName(editor, Strings.Get("KnowledgeNodeText"));
            var finished = false;
            void Finish(bool save)
            {
                if (finished) return;
                finished = true;
                if (save && !string.IsNullOrWhiteSpace(editor.Text) && editor.Text != original.Text)
                {
                    if (!owner._paper.KnowledgeNodes.Contains(node) ||
                        !KnowledgeHistory.SameVersion(node.TextVersion, original.TextVersion) ||
                        !KnowledgeHistory.SameText(node, original))
                        owner.Notice(Strings.Get("KnowledgeStale"));
                    else if (owner.Commit(() => node.SetText(editor.Text))) return;
                    finished = false;
                    return;
                }
                line.Children.Remove(editor);
                text.Visibility = Visibility.Visible;
            }
            var composing = false;
            TextCompositionManager.AddPreviewTextInputStartHandler(editor, (_, _) => composing = true);
            TextCompositionManager.AddPreviewTextInputHandler(editor, (_, _) =>
                editor.Dispatcher.BeginInvoke(() => composing = false, DispatcherPriority.Input));
            editor.PreviewKeyDown += (_, e) =>
            {
                if (composing || e.Key is not (Key.Escape or Key.Enter) || Keyboard.Modifiers != ModifierKeys.None) return;
                e.Handled = true;
                Finish(e.Key == Key.Enter);
                if (finished) owner._treeList.Focus();
            };
            editor.LostKeyboardFocus += (_, _) => Finish(true);
            text.Visibility = Visibility.Collapsed;
            line.Children.Add(editor);
            editor.Focus();
            editor.CaretIndex = editor.Text.Length;
        }

        public KnowledgeRowVisual()
        {
            DataContextChanged += (_, e) =>
            {
                if (e.NewValue is Row row) Render(row);
                else Children.Clear();
            };
        }

        internal void Render(Row row)
        {
            var owner = row.Owner;
            Children.Clear();
            var line = new DockPanel { Margin = new Thickness(Math.Min(12, row.Depth) * 12, 1, 0, 0), LastChildFill = true };
            var node = row.Node;
            var key = node?.Id ?? "";
            var closed = owner._state.Collapsed.Contains(key);
            var childCount = node == null ? owner._tree.PendingNodes.Count : owner._tree.Children(node.Id).Count;
            var disclosure = TextButton(childCount == 0 ? "·" : closed ? "▸" : "▾", () => owner.Toggle(key),
                closed ? "KnowledgeExpand" : "KnowledgeCollapse");
            disclosure.IsEnabled = childCount > 0;
            disclosure.Width = 25;
            disclosure.Padding = new Thickness(1);
            disclosure.VerticalAlignment = VerticalAlignment.Top;
            DockPanel.SetDock(disclosure, Dock.Left);
            line.Children.Add(disclosure);

            var text = Label(node?.Text ?? Strings.Format("KnowledgePending", childCount));
            text.VerticalAlignment = VerticalAlignment.Center;
            if (owner._state.Selected == node?.Id && node != null) text.FontWeight = FontWeights.SemiBold;
            if (node != null)
            {
                var actions = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Top };
                foreach (var button in new[]
                {
                    TextButton("+", () => owner.LockDestination(node), "KnowledgeAddChild"),
                    TextButton("−", () => owner.DeleteNode(node), "KnowledgeDelete"),
                    TextButton("✦", () => owner.OrganizeBranch(node), "KnowledgeAiOrganize")
                })
                {
                    button.ToolTip = AutomationProperties.GetName(button);
                    actions.Children.Add(button);
                }
                DockPanel.SetDock(actions, Dock.Right);
                line.Children.Add(actions);
                ContextMenu = owner.NodeMenu(node);
                text.MouseLeftButtonDown += (_, e) =>
                {
                    if (e.ClickCount == 2)
                    {
                        e.Handled = true;
                        BeginInlineEdit(owner, node, line, text);
                        return;
                    }
                    if (Equals(owner._treeList.SelectedItem, row)) owner.ExpandTreeRow(row);
                    owner._drag = (e.GetPosition(owner), node.Id);
                };
                text.MouseMove += (_, e) =>
                {
                    if (e.LeftButton != MouseButtonState.Pressed || owner._drag is not { } drag || drag.Id != node.Id ||
                        (e.GetPosition(owner) - drag.Start).Length < 8) return;
                    owner._drag = null;
                    DragDrop.DoDragDrop(text, new DataObject(OwnDragFormat, $"{owner._paper.Id}:{node.Id}"), DragDropEffects.Move);
                };
                line.AllowDrop = true;
                line.DragOver += (_, e) =>
                {
                    var moving = owner.DraggedNode(e);
                    var target = owner.DropTarget(node, e.GetPosition(line).Y, line.ActualHeight);
                    e.Effects = moving != null && !ReferenceEquals(moving, node) && owner._tree.CanMove(moving, target.Parent)
                        ? DragDropEffects.Move : DragDropEffects.None;
                    e.Handled = true;
                };
                line.Drop += (_, e) =>
                {
                    if (owner.DraggedNode(e) is { } moving && !ReferenceEquals(moving, node))
                    {
                        var target = owner.DropTarget(node, e.GetPosition(line).Y, line.ActualHeight);
                        owner.Move(moving, target.Parent, target.After, target.Placement);
                    }
                    e.Handled = true;
                };
            }
            else
            {
                ContextMenu = null;
                var organize = Button("KnowledgeAiOrganize", owner.OrganizePending);
                DockPanel.SetDock(organize, Dock.Right);
                line.Children.Add(organize);
            }
            line.Children.Add(text);
            Children.Add(line);

            if (node != null && node.Id == owner._state.Selected)
            {
                var detail = new StackPanel { Margin = new Thickness(Math.Min(12, row.Depth) * 12 + 26, 0, 1, 7) };
                if (owner._tree.IsRepaired(node)) detail.Children.Add(Label(Strings.Get("KnowledgeRepair"), true));
                if (owner._paper.KnowledgeConflicts.Any(c => c.NodeId == node.Id))
                    detail.Children.Add(Button("KnowledgeConflicts", () => owner.ShowConflicts(node)));
                if (detail.Children.Count > 0) Children.Add(detail);
            }
        }

        internal void ShowDisclosure(bool expanded)
        {
            if (Children.Count == 0 || Children[0] is not DockPanel line ||
                line.Children.Count == 0 || line.Children[0] is not Button disclosure) return;
            disclosure.Content = expanded ? "▾" : "▸";
            AutomationProperties.SetName(disclosure, Strings.Get(expanded ? "KnowledgeCollapse" : "KnowledgeExpand"));
        }
    }

    private KnowledgeNode? DraggedNode(DragEventArgs e)
    {
        var data = e.Data.GetData(OwnDragFormat) as string;
        var prefix = _paper.Id + ":";
        return data?.StartsWith(prefix, StringComparison.Ordinal) == true
            ? _tree.Nodes.GetValueOrDefault(data[prefix.Length..]) : null;
    }

    private (KnowledgeNode? Parent, string? After, string Placement) DropTarget(KnowledgeNode node, double y, double height)
    {
        if (y > height / 4 && y < height * 3 / 4) return (node, null, KnowledgePlacements.Manual);
        var pending = _tree.IsPending(node);
        var parent = pending || node.ParentId == null ? null : _tree.Nodes.GetValueOrDefault(node.ParentId);
        var placement = pending ? KnowledgePlacements.Pending : KnowledgePlacements.Manual;
        if (y >= height * 3 / 4) return (parent, node.Id, placement);
        var after = Siblings(parent, placement).TakeWhile(sibling => sibling.Id != node.Id).LastOrDefault()?.Id ?? "";
        return (parent, after, placement);
    }
}
