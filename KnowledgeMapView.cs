using System.Globalization;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;

namespace PaperTodo;

internal sealed class KnowledgeMapView : FrameworkElement
{
    private sealed class MapNode(string id, string label, KnowledgeNode? node, int depth, MapNode? parent)
    {
        public string Id { get; } = id;
        public string Label { get; } = label;
        public KnowledgeNode? Node { get; } = node;
        public int Depth { get; } = depth;
        public MapNode? Parent { get; } = parent;
        public List<MapNode> Children { get; } = [];
        public bool HasChildren { get; set; }
        public Rect Bounds { get; set; }
        public double Width { get; set; }
        public double Height { get; set; }
        public double BranchHeight { get; set; }
        public double Top { get; set; }
        public FormattedText? Expanded { get; set; }
        public double CenterY { get; set; }
    }

    private readonly KnowledgeViewState _state;
    private readonly PaperData _paper;
    private readonly Action _save;
    private readonly Action<string?> _select;
    private readonly Action<string> _collapse;
    private readonly Func<KnowledgeNode, ContextMenu> _menu;
    private readonly List<MapNode> _nodes = [];
    private Size _extent = new();
    private Point? _dragStart;
    private Point _panStart;
    private bool _dragged;
    private bool _initialized;
    private const string PendingId = "\0";
    private const double NodeHeight = 33;
    private const double RowPitch = 48;
    private const double ColumnGap = 38;
    private const double MinZoom = 0.0001;

    public KnowledgeMapView(KnowledgeViewState state, PaperData paper, Action save, Action<string?> select,
        Action<string> collapse, Func<KnowledgeNode, ContextMenu> menu)
    {
        _state = state; _paper = paper; _save = save; _select = select; _collapse = collapse; _menu = menu;
        Focusable = true;
        ClipToBounds = true;
        AutomationProperties.SetName(this, Strings.Get("KnowledgeMap"));
    }

    public void Update(KnowledgeTree tree, string rootTitle)
    {
        _nodes.Clear();
        var root = new MapNode("", rootTitle, null, 0, null);
        _nodes.Add(root);
        var stack = new Stack<(MapNode Parent, KnowledgeNode Node)>();
        if (_state.Focus != null && tree.Nodes.TryGetValue(_state.Focus, out var focus))
            stack.Push((root, focus));
        else
        {
            foreach (var node in tree.Children(null).Reverse()) stack.Push((root, node));
            if (tree.PendingNodes.Count > 0)
            {
                var pending = new MapNode(PendingId, Strings.Format("KnowledgePending", tree.PendingNodes.Count), null, 1, root)
                    { HasChildren = true };
                root.Children.Add(pending);
                _nodes.Add(pending);
                if (!_state.MapCollapsed.Contains(PendingId))
                    foreach (var node in tree.PendingNodes.Reverse()) stack.Push((pending, node));
            }
        }
        while (stack.TryPop(out var pending))
        {
            var (parent, node) = pending;
            var children = tree.Children(node.Id);
            var current = new MapNode(node.Id, node.DisplayText, node, parent.Depth + 1, parent) { HasChildren = children.Count > 0 };
            parent.Children.Add(current);
            _nodes.Add(current);
            if (!_state.MapCollapsed.Contains(node.Id))
                foreach (var child in children.Reverse()) stack.Push((current, child));
        }

        LayoutNodes();
        if (!_initialized)
        {
            _initialized = true;
            Dispatcher.BeginInvoke(() =>
            {
                if (_state.MapX != 0 || _state.MapY != 0 || _state.MapScale != 1) return;
                if (ActualWidth < 410 && (_state.Selected != null || _state.Focus != null)) Center(_state.Selected ?? _state.Focus);
                else Fit();
            }, DispatcherPriority.Loaded);
        }
    }

    private void LayoutNodes()
    {
        var widths = new double[_nodes.Max(node => node.Depth) + 1];
        foreach (var node in _nodes)
        {
            node.Width = Math.Clamp(Text(node.Label).WidthIncludingTrailingWhitespace + (node.HasChildren ? 34 : 20), 70, 238);
            node.Height = NodeHeight;
            node.Expanded = null;
            if (node.Id == _state.Selected && node.Node != null)
            {
                var full = Text(node.Node.Text);
                node.Width = Math.Clamp(full.WidthIncludingTrailingWhitespace + (node.HasChildren ? 34 : 20), 70, 238);
                full.MaxTextWidth = node.Width - (node.HasChildren ? 31 : 15);
                full.Trimming = TextTrimming.None;
                node.Expanded = full;
                node.Height = Math.Max(NodeHeight, full.Height + 14);
            }
            widths[node.Depth] = Math.Max(widths[node.Depth], node.Width);
        }
        var columns = new double[widths.Length];
        columns[0] = 20;
        for (var i = 1; i < widths.Length; i++) columns[i] = columns[i - 1] + widths[i - 1] + ColumnGap;
        foreach (var node in _nodes.AsEnumerable().Reverse())
            node.BranchHeight = Math.Max(node.Height + RowPitch - NodeHeight, node.Children.Sum(c => c.BranchHeight));
        foreach (var node in _nodes)
        {
            node.CenterY = node.Top + node.BranchHeight / 2;
            var top = node.CenterY - node.Children.Sum(c => c.BranchHeight) / 2;
            foreach (var child in node.Children)
            {
                child.Top = top;
                top += child.BranchHeight;
            }
            node.Bounds = new Rect(columns[node.Depth], node.CenterY - node.Height / 2, node.Width, node.Height);
        }
        _extent = new Size(columns[^1] + widths[^1] + 20, _nodes[0].BranchHeight);
        InvalidateVisual();
    }

    private FormattedText Text(string value)
    {
        return new FormattedText(value, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight,
            new Typeface(AppTypography.UiFontFamily, FontStyles.Normal, FontWeights.Normal, FontStretches.Normal),
            13, Theme.TextBrush, VisualTreeHelper.GetDpi(this).PixelsPerDip);
    }

    protected override void OnRender(DrawingContext context)
    {
        base.OnRender(context);
        context.DrawRectangle(Brushes.Transparent, null, new Rect(RenderSize));
        if (_nodes.Count == 0) return;
        var scale = Math.Clamp(_state.MapScale, MinZoom, 3);
        var visible = new Rect(-_state.MapX / scale, -_state.MapY / scale, ActualWidth / scale, ActualHeight / scale);
        context.PushTransform(new TranslateTransform(_state.MapX, _state.MapY));
        context.PushTransform(new ScaleTransform(scale, scale));
        var line = new Pen(Theme.PaperBorderBrush, 1.25);
        var selected = new Pen(Theme.ActiveBrush, 1.65);
        foreach (var node in _nodes)
        {
            if (node.Parent is not { } parent) continue;
            var from = new Point(parent.Bounds.Right, parent.CenterY);
            var to = new Point(node.Bounds.Left, node.CenterY);
            var edge = new Rect(from, to); edge.Inflate(1, 1);
            if (!edge.IntersectsWith(visible)) continue;
            var midpoint = (from.X + to.X) / 2;
            var geometry = new StreamGeometry();
            using (var path = geometry.Open())
            {
                path.BeginFigure(from, false, false);
                path.BezierTo(new Point(midpoint, from.Y), new Point(midpoint, to.Y), to, true, true);
            }
            context.DrawGeometry(null, line, geometry);
        }
        foreach (var node in _nodes.Where(node => visible.IntersectsWith(node.Bounds)))
        {
            var isSelected = _state.Selected == node.Id;
            context.DrawRoundedRectangle(isSelected ? Theme.HoverBrush : Theme.SurfaceBrush,
                isSelected ? selected : line, node.Bounds, 5, 5);
            var text = node.Expanded ?? Text(node.Label);
            if (node.Expanded == null)
            {
                text.MaxTextWidth = node.Width - (node.HasChildren ? 31 : 15);
                text.MaxLineCount = 1;
                text.Trimming = TextTrimming.CharacterEllipsis;
            }
            context.DrawText(text, new Point(node.Bounds.Left + 8, node.CenterY - text.Height / 2));
            if (node.HasChildren)
            {
                var glyph = Text(_state.MapCollapsed.Contains(node.Id) ? "▸" : "▾");
                context.DrawText(glyph, new Point(node.Bounds.Right - 17, node.CenterY - glyph.Height / 2));
            }
        }
        context.Pop();
        context.Pop();
    }

    public void Fit()
    {
        if (_extent.Width <= 0 || ActualWidth <= 0 || ActualHeight <= 0) return;
        _state.MapScale = Math.Clamp(Math.Min(ActualWidth / _extent.Width, ActualHeight / _extent.Height), MinZoom, 1);
        _state.MapX = (ActualWidth - _extent.Width * _state.MapScale) / 2;
        _state.MapY = (ActualHeight - _extent.Height * _state.MapScale) / 2;
        Changed();
    }

    public void Center(string? id)
    {
        var node = _nodes.Find(node => node.Id == (id ?? "")) ?? _nodes.FirstOrDefault();
        if (node == null) return;
        _state.MapX = ActualWidth / 2 - (node.Bounds.Left + node.Width / 2) * _state.MapScale;
        _state.MapY = Math.Max(8, (ActualHeight - node.Height * _state.MapScale) / 2) - node.Bounds.Top * _state.MapScale;
        Changed();
    }

    public void ZoomBy(double factor) => ZoomAt(new Point(ActualWidth / 2, ActualHeight / 2), factor);
    public void RefreshSelection()
    {
        if (_nodes.Count == 0) return;
        var selected = _nodes.Find(node => node.Id == _state.Selected);
        var previous = selected?.CenterY ?? 0;
        var previousLeft = selected?.Bounds.Left ?? 0;
        LayoutNodes();
        if (selected == null) return;
        var scale = _state.MapScale;
        _state.MapY += (previous - selected.CenterY) * scale;
        _state.MapX += (previousLeft - selected.Bounds.Left) * scale;
        if (selected.Expanded != null)
        {
            var top = selected.Bounds.Top * scale;
            var bottom = selected.Bounds.Bottom * scale;
            _state.MapY = Math.Max(8 - top, Math.Min(_state.MapY, ActualHeight - 8 - bottom));
            _state.MapX = Math.Max(8 - selected.Bounds.Left * scale,
                Math.Min(_state.MapX, ActualWidth - 8 - selected.Bounds.Right * scale));
        }
        Changed();
    }

    private void ZoomAt(Point at, double factor)
    {
        var old = _state.MapScale;
        if (!double.IsFinite(old) || old <= 0) old = 1;
        var scale = Math.Clamp(old * factor, MinZoom, 3);
        _state.MapX = at.X - (at.X - _state.MapX) * scale / old;
        _state.MapY = at.Y - (at.Y - _state.MapY) * scale / old;
        _state.MapScale = scale;
        Changed();
    }

    private void Changed()
    {
        InvalidateVisual();
        _save();
    }

    protected override void OnMouseWheel(MouseWheelEventArgs e)
    {
        ZoomAt(e.GetPosition(this), e.Delta > 0 ? 1.16 : 1 / 1.16);
        e.Handled = true;
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        Focus();
        CaptureMouse();
        _dragStart = e.GetPosition(this);
        _panStart = new Point(_state.MapX, _state.MapY);
        _dragged = false;
        e.Handled = true;
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        if (_dragStart is not { } start || !IsMouseCaptured) return;
        var change = e.GetPosition(this) - start;
        if (!_dragged && change.Length < 4) return;
        _dragged = true;
        _state.MapX = _panStart.X + change.X;
        _state.MapY = _panStart.Y + change.Y;
        Changed();
    }

    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        if (IsMouseCaptured) ReleaseMouseCapture();
        _dragStart = null;
        if (_dragged) return;
        var node = Hit(e.GetPosition(this), out var local);
        if (node == null) return;
        if (node.HasChildren && local.X >= node.Bounds.Right - 23) _collapse(node.Id);
        else if (node.Node != null) _select(node.Id);
        if (e.ClickCount == 2 && node.Node != null) OpenMenu(node.Node);
        e.Handled = true;
    }

    protected override void OnMouseRightButtonUp(MouseButtonEventArgs e)
    {
        if (Hit(e.GetPosition(this), out _)?.Node is { } node)
        {
            _select(node.Id);
            OpenMenu(node);
            e.Handled = true;
        }
    }

    private MapNode? Hit(Point position, out Point local)
    {
        local = new Point((position.X - _state.MapX) / _state.MapScale, (position.Y - _state.MapY) / _state.MapScale);
        var point = local;
        return _nodes.Find(node => node.Bounds.Contains(point));
    }

    private void OpenMenu(KnowledgeNode node)
    {
        var menu = _menu(node);
        menu.PlacementTarget = this;
        ContextMenu = menu;
        menu.IsOpen = true;
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        var current = _nodes.Find(node => node.Id == _state.Selected) ?? _nodes.FirstOrDefault();
        if (current == null) return;
        MapNode? target = e.Key switch
        {
            Key.Left => current.Parent,
            Key.Right => current.Children.FirstOrDefault(),
            Key.Up => _nodes.LastOrDefault(n => n.Depth == current.Depth && n.CenterY < current.CenterY),
            Key.Down => _nodes.Find(n => n.Depth == current.Depth && n.CenterY > current.CenterY),
            _ => null
        };
        if (target != null)
        {
            _select(target.Node?.Id);
            Center(target.Id);
            e.Handled = true;
        }
        else if (e.Key is Key.Enter or Key.Apps && current.Node != null)
        {
            OpenMenu(current.Node);
            e.Handled = true;
        }
        else if (e.Key == Key.Space && current.HasChildren)
        {
            _collapse(current.Id);
            e.Handled = true;
        }
    }
}
