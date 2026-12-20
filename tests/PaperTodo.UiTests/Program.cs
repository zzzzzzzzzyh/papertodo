using System.IO;
using System.Reflection;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Markup;
using System.Windows.Threading;
using System.Xml.Linq;
using PaperTodo;

internal static class Program
{
    const BindingFlags Private = BindingFlags.NonPublic | BindingFlags.Instance;
    static void Check(bool condition, string description) { if (!condition) throw new Exception(description); Console.WriteLine("PASS " + description); }
    static void Pump()
    {
        var frame = new DispatcherFrame();
        Dispatcher.CurrentDispatcher.BeginInvoke(() => frame.Continue = false, DispatcherPriority.ApplicationIdle);
        Dispatcher.PushFrame(frame);
    }

    static T? FindControl<T>(DependencyObject element) where T : DependencyObject
    {
        if (element is T match) return match;
        return LogicalTreeHelper.GetChildren(element).OfType<DependencyObject>()
            .Select(FindControl<T>).FirstOrDefault(child => child != null);
    }
    [STAThread]
    static int Main(string[] args)
    {
        var output = args.Length > 0 && args[0] != TestDesktop.ChildFlag
            ? Path.GetFullPath(args[0]) : Path.Combine(AppContext.BaseDirectory, "evidence");
        Directory.CreateDirectory(output);
        if (args.Contains("--verify-roundtrip"))
        {
            var before = SyncProtocol.Deserialize(File.ReadAllText(Path.Combine(output, "cross-platform-fixture.json")));
            var phone = SyncProtocol.Deserialize(File.ReadAllText(Path.Combine(output, "phone-roundtrip.json")));
            var merged = DataMergeEngine.Merge(before, phone).MergedState;
            Check(merged.Papers.Single(p => p.Id == "note").NoteCanvasElements.Count == 1, "Dart roundtrip retains code canvas");
            var item = merged.Papers.Single(p => p.Id == "todo").Items.Single(i => i.Id == "item");
            Check(item.Done && item.TodoColumnWidths.SequenceEqual(new[] { 0.3, 0.7 }), "Dart edit and column widths reach Windows together");
            return 0;
        }
        // Pin, focus and dialog tests must never cover the user's windows.
        if (!TestDesktop.IsIsolated()) return TestDesktop.Run();

        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        try
        {
            XNamespace ns = "http://schemas.microsoft.com/winfx/2006/xaml/presentation";
            var xaml = XDocument.Load(Path.Combine(AppContext.BaseDirectory, "TestResources.xaml"));
            var resources = new XElement(ns + "ResourceDictionary", xaml.Root!.Attributes().Where(a => a.IsNamespaceDeclaration),
                xaml.Root.Element(ns + "Application.Resources")!.Elements());
            app.Resources = (ResourceDictionary)XamlReader.Parse(resources.ToString());
            using var controller = new AppController();
            controller.State.Papers.Clear(); controller.State.SyncTombstones.Clear();
            controller.State.SyncEnabled = false; controller.State.UseCapsuleMode = false;
            controller.State.UseDeepCapsuleMode = false; controller.State.EnableAnimations = false;
            var note = new PaperData { Id = "note", Type = "note", Content = "before", UpdatedAt = 10,
                NoteCanvasElements = new() { new() { Id = "code", Text = "preserved code" } } };
            var todo = new PaperData { Id = "todo", Type = "todo", UpdatedAt = 10,
                Items = new() { new() { Id = "item", Text = "task", UpdatedAt = 10,
                    TodoColumnCount = 2, TodoExtraColumns = new() { "extra" }, TodoColumnWidths = new() { 0.3, 0.7 } } } };
            controller.State.Papers.AddRange(new[] { note, todo });
            var noteWindow = controller.GetOrCreatePaperWindow(note);
            var todoWindow = controller.GetOrCreatePaperWindow(todo);
            var incoming = SyncProtocol.Clone(controller.State);
            incoming.Papers[0].Content = "remote"; incoming.Papers[0].UpdatedAt = 20;
            controller.ApplySyncMergeResult(DataMergeEngine.Merge(controller.State, incoming).MergedState);
            var editor = (MarkdownTextBox)typeof(PaperWindow).GetField("_noteBox", Private)!.GetValue(noteWindow)!;
            editor.Document.Replace(0, editor.Document.TextLength, "local edit after sync");
            controller.UpdatePaperTitle(note, "local");
            note.X = 345; note.Width = 420;
            todoWindow.AddItemAfter(todo.Items[0], "added after sync");
            controller.SaveNow(sync: true, notifySync: false);
            var saved = controller.Store.DeserializeState(File.ReadAllText(controller.Store.FilePath))!;
            Check(ReferenceEquals(note, controller.State.Papers[0]), "live paper identity survives sync");
            Check(saved.Papers[0].Content == editor.Text && saved.Papers[0].Content == "local edit after sync", "actual Markdown editor changes reach disk after sync");
            Check(saved.Papers[0].Title == "local" && saved.Papers[0].X == 345 && saved.Papers[0].Width == 420, "title and geometry reach disk after sync");
            Check(saved.Papers[1].Items.Any(i => i.Text == "added after sync"), "actual todo insertion reaches disk after sync");

            var knowledge = controller.CreatePaper(PaperTypes.Knowledge, show: true)!;
            var knowledgeWindow = controller.GetOrCreatePaperWindow(knowledge);
            knowledgeWindow.Show();
            Pump();
            controller.State.FullscreenTopmostMode = FullscreenTopmostModes.StayOnTop;
            foreach (var window in new[] { knowledgeWindow, noteWindow, todoWindow })
            {
                var pin = (Button)typeof(PaperWindow).GetField("_desktopPinButton", Private)!.GetValue(window)!;
                pin.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                Check(window.Topmost, "the title-bar pin enables always-on-top");
                pin.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                Check(!window.Topmost, "the title-bar pin releases always-on-top");
            }
            var knowledgeView = (Grid)typeof(PaperWindow).GetField("_knowledgeView", Private)!.GetValue(knowledgeWindow)!;
            var viewType = knowledgeView.GetType();
            var quick = (TextBox)viewType.GetField("_input", Private)!.GetValue(knowledgeView)!;
            const string first = "C# increment\r\nCount++ can lose updates.";
            quick.Text = first;
            viewType.GetMethod("Submit", Private)!.Invoke(knowledgeView, null);
            Pump();
            var firstNode = knowledge.KnowledgeNodes.Single();
            Check(firstNode.Content == first && firstNode.Text == first && firstNode.ParentId == null && quick.Text.Length == 0,
                "knowledge window saves one verbatim multiline entry and clears input afterwards");
            Check(File.Exists(controller.Store.KnowledgeUpgradeBackupPath) &&
                controller.Store.DeserializeState(File.ReadAllText(controller.Store.KnowledgeUpgradeBackupPath))!.Papers.All(p => p.Type != PaperTypes.Knowledge),
                "first knowledge paper creates a parseable pre-upgrade backup");
            Check(controller.Store.DeserializeState(File.ReadAllText(controller.Store.FilePath))!.Papers.Last().KnowledgeNodes.Single().Content == first,
                "knowledge entry is present on disk before background analysis");
            viewType.GetMethod("LockDestination", Private)!.Invoke(knowledgeView, new object?[] { firstNode, null });
            quick.Text = "JDK 1.8 and C++";
            viewType.GetMethod("Submit", Private)!.Invoke(knowledgeView, null);
            Pump();
            var child = knowledge.KnowledgeNodes.Single(n => n.ParentId == firstNode.Id);
            Check(child.Placement == "manual", "explicit knowledge destination persists a child");

            var device = viewType.GetField("_device", Private)!.GetValue(knowledgeView)!;
            var preferences = device.GetType().GetProperty("Preferences")!.GetValue(device)!;
            var aiEnabled = preferences.GetType().GetProperty("AiEnabled")!;
            var verified = preferences.GetType().GetProperty("ConnectionVerified")!;
            aiEnabled.SetValue(preferences, true);
            verified.SetValue(preferences, true);
            var scopeSelected = false;
            Dispatcher.CurrentDispatcher.BeginInvoke(() =>
            {
                var dialog = app.Windows.OfType<Window>().Single(w => w.Title == Strings.Get("KnowledgeAiOrganize"));
                var picker = FindControl<TreeView>(dialog);
                var selected = picker?.SelectedItem as TreeViewItem;
                scopeSelected = selected?.Tag == firstNode &&
                    selected.Items.OfType<TreeViewItem>().Any(item => item.Tag == child) &&
                    FindControl<TextBox>(dialog) == null;
                dialog.Close();
            }, DispatcherPriority.ApplicationIdle);
            viewType.GetMethod("OrganizeBranch", Private)!.Invoke(knowledgeView, [firstNode]);
            Pump();
            aiEnabled.SetValue(preferences, false);
            verified.SetValue(preferences, false);
            Check(scopeSelected, "AI organization opens an expanded tree with the current branch and descendants");
            viewType.GetMethod("ShowSettings", Private)!.Invoke(knowledgeView, null);
            var settingsWindow = app.Windows.OfType<Window>().Single(w => w.Title == Strings.Get("KnowledgeSettings"));
            var originalTheme = controller.State.Theme;
            try
            {
                foreach (var mode in new[] { "light", "dark" })
                {
                    controller.State.Theme = mode;
                    Theme.Invalidate();
                    viewType.GetMethod("RefreshTheme")!.Invoke(knowledgeView, null);
                    Pump();
                    var provider = FindControl<ComboBox>(settingsWindow)!;
                    provider.ApplyTemplate();
                    var selectedProvider = (ComboBoxItem)provider.SelectedItem;
                    Check(Equals(settingsWindow.Background, Theme.PaperBrush) &&
                        Equals(provider.Foreground, Theme.TextBrush) && Equals(provider.Background, Theme.PaperBrush) &&
                        Equals(selectedProvider.Foreground, Theme.TextBrush),
                        $"knowledge provider text and dropdown palette follow the {mode} theme");
                }
                Check(!knowledgeWindow.IsEnabled && settingsWindow.IsEnabled, "knowledge settings only disable the paper owner");
                typeof(PaperWindow).GetMethod("ActivateFromDeepCapsuleSlot", Private)!.Invoke(knowledgeWindow, null);
                Check(settingsWindow.Topmost && !knowledge.IsCollapsed, "the deep capsule brings open settings forward without collapsing the paper");
            }
            finally
            {
                settingsWindow.Close();
                controller.State.Theme = originalTheme;
                Theme.Invalidate();
                viewType.GetMethod("RefreshTheme")!.Invoke(knowledgeView, null);
            }
            Pump();
            Check(knowledgeWindow.IsEnabled, "closing knowledge settings restores interaction with the paper");

            var header = (StackPanel)viewType.GetField("_header", Private)!.GetValue(knowledgeView)!;
            var body = (ContentControl)viewType.GetField("_body", Private)!.GetValue(knowledgeView)!;
            var menu = (WrapPanel)header.Children[0];
            ((Button)menu.Children[1]).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            Pump();
            Check(body.Content?.GetType().Name == "KnowledgeMapView", "knowledge paper switches to its real mind map");
            var map = body.Content!;
            var mapNodes = (System.Collections.IEnumerable)map.GetType().GetField("_nodes", Private)!.GetValue(map)!;
            var parentVisual = mapNodes.Cast<object>().Single(n => (string)n.GetType().GetProperty("Id")!.GetValue(n)! == firstNode.Id);
            double ParentHeight() => ((Rect)parentVisual.GetType().GetProperty("Bounds")!.GetValue(parentVisual)!).Height;
            var compactHeight = ParentHeight();
            viewType.GetMethod("SetSelection", Private)!.Invoke(knowledgeView, [firstNode.Id]);
            Pump();
            Check(ParentHeight() > compactHeight, "selected multiline map node expands beyond its first line");
            viewType.GetMethod("SetSelection", Private)!.Invoke(knowledgeView, [child.Id]);
            Pump();
            Check(ParentHeight() == compactHeight, "previous map node folds back when selection changes");
            ((Button)((WrapPanel)header.Children[0]).Children[1]).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            Pump();
            Check(body.Content is ListBox { SelectedItem: not null }, "switching back to the tree retains node selection");
            var tree = body.Content as ListBox ?? throw new InvalidOperationException("Expected the knowledge tree.");
            var findRow = viewType.GetMethod("FindRow", BindingFlags.NonPublic | BindingFlags.Static)!;
            StackPanel FirstRow() => (StackPanel)findRow.Invoke(null, [tree.ItemContainerGenerator.ContainerFromIndex(0)])!;
            var nodeLine = (DockPanel)FirstRow().Children[0];
            var nodeText = nodeLine.Children.OfType<TextBlock>().Single();
            Check(nodeText.Text == first && nodeText.TextWrapping == TextWrapping.Wrap,
                "unselected knowledge rows display full multiline text");
            tree.SelectedIndex = 0;
            Pump();
            Check(FirstRow().Children.Count == 1, "selecting the node does not add a duplicate text region");
            TextBox StartInlineEdit()
            {
                var line = (DockPanel)FirstRow().Children[0];
                FirstRow().GetType().GetMethod("BeginInlineEdit", BindingFlags.NonPublic | BindingFlags.Static)!
                    .Invoke(null, [knowledgeView, firstNode, line, line.Children.OfType<TextBlock>().Single()]);
                Pump();
                return line.Children.OfType<TextBox>().Single();
            }
            knowledgeWindow.Activate();
            var inline = StartInlineEdit();
            Check(inline.Text == first && inline.IsKeyboardFocused, "tree editing focuses the full inline text");
            inline.Text = "Edited inline";
            quick.Focus();
            Pump();
            Check(firstNode.Text == "Edited inline", "leaving the inline editor saves the knowledge point");
            viewType.GetMethod("Undo", Private)!.Invoke(knowledgeView, null);
            Pump();
            Check(firstNode.Text == first, "one undo restores the original inline text");
            void PressInlineKey(System.Windows.Input.Key key)
            {
                var input = StartInlineEdit();
                input.Text = "Keyboard edit";
                input.RaiseEvent(new System.Windows.Input.KeyEventArgs(System.Windows.Input.Keyboard.PrimaryDevice,
                    PresentationSource.FromVisual(input)!, Environment.TickCount, key)
                    { RoutedEvent = System.Windows.Input.Keyboard.PreviewKeyDownEvent });
                Pump();
            }
            PressInlineKey(System.Windows.Input.Key.Escape);
            Check(firstNode.Text == first, "Escape discards the inline edit");
            PressInlineKey(System.Windows.Input.Key.Enter);
            Check(firstNode.Text == "Keyboard edit", "Enter saves the inline edit");
            viewType.GetMethod("Undo", Private)!.Invoke(knowledgeView, null);
            Pump();
            var shown = tree.Items.Count;
            ((Button)((DockPanel)FirstRow().Children[0]).Children[0]).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            Pump();
            Check(tree.Items.Count == shown - 1 &&
                ((DockPanel)FirstRow().Children[0]).Children.OfType<TextBlock>().Single().Text == first,
                "collapsing a branch only hides its descendants");
            ((Button)((DockPanel)FirstRow().Children[0]).Children[0]).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            Pump();

            ((Button)((WrapPanel)header.Children[0]).Children[0]).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            var query = (TextBox)viewType.GetField("_query", Private)!.GetValue(knowledgeView)!;
            query.Text = "C++";
            var results = (ListBox)viewType.GetField("_results", Private)!.GetValue(knowledgeView)!;
            var timeout = DateTime.UtcNow.AddSeconds(3);
            while (results.Items.Count == 0 && DateTime.UtcNow < timeout) { Thread.Sleep(20); Pump(); }
            var hit = ((ListBoxItem)results.Items[0]).Tag;
            Check((string?)hit?.GetType().GetProperty("Id")!.GetValue(hit) == child.Id,
                "search recognizes C++ and selects the matching knowledge entry");
            viewType.GetMethod("LocateResult", Private)!.Invoke(knowledgeView, new object?[] { child.Id });
            Pump();
            Check(body.Content is ListBox { SelectedItem: not null }, "search navigates to the real tree row");
            viewType.GetMethod("Undo", Private)!.Invoke(knowledgeView, null);
            Check(knowledge.KnowledgeNodes.Single().Id == firstNode.Id, "knowledge undo removes only the last operation");

            var previewMethod = viewType.GetMethod("ShowOrganizationPreview", Private)!;
            var changes = JsonSerializer.Deserialize("""
                [{"kind":"move","sources":["s1"],"results":[{"text":null,"parent":"new1"}]},
                 {"kind":"add","sources":[],"results":[{"id":"new1","text":"Concurrency","parent":null}]}]
                """, previewMethod.GetParameters()[0].ParameterType, new JsonSerializerOptions(JsonSerializerDefaults.Web));
            previewMethod.Invoke(knowledgeView, [changes, new Dictionary<string,string> { ["s1"] = firstNode.Id }, null, (Func<bool>)(() => false)]);
            Pump();
            var preview = app.Windows.OfType<Window>().Single(w => w.Title == Strings.Get("KnowledgePreview"));
            var cards = (StackPanel)FindControl<ScrollViewer>(preview)!.Content;
            var addBox = FindControl<CheckBox>(cards.Children[0])!;
            var moveBox = FindControl<CheckBox>(cards.Children[1])!;
            Check(cards.Children.Count == 2 && FindControl<TextBlock>(cards.Children[1])!.Text.Contains("Concurrency"),
                "preview groups changes and resolves temporary destinations");
            void Toggle(CheckBox box)
            {
                box.IsChecked = !box.IsChecked;
                box.RaiseEvent(new RoutedEventArgs(CheckBox.ClickEvent));
            }
            Toggle(addBox);
            Check(!moveBox.IsEnabled && moveBox.IsChecked == false && knowledge.KnowledgeNodes.Count == 1,
                "deselecting a new parent deselects dependent changes without mutating the paper");
            Toggle(addBox);
            Toggle(moveBox);
            FindControl<Button>(preview)!.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            Pump();
            Check(firstNode.ParentId == knowledge.KnowledgeNodes.Single(n => n.Content == "Concurrency").Id,
                "accepting the preview places the original under a new heading");
            viewType.GetMethod("Undo", Private)!.Invoke(knowledgeView, null);
            Check(knowledge.KnowledgeNodes.Single().ParentId == null, "one undo restores the pre-organization tree");

            var builtMenu = (ContextMenu)typeof(PaperWindow).GetMethod("BuildPaperContextMenu", Private)!.Invoke(knowledgeWindow,
                new object?[] { false })!;
            Check(builtMenu.Items.OfType<MenuItem>().Any(item => item.Header?.ToString() == Strings.Get("KnowledgeNewPaper")),
                "paper context menu exposes new knowledge paper");

            controller.State.WindowDisplayMode = WindowDisplayModes.Outline;
            controller.ShowOutlineWindow();
            var outline = (OutlineWindow)typeof(AppController).GetField("_outlineWindow", Private)!.GetValue(controller)!;
            typeof(OutlineWindow).GetField("_selectedPaperId", Private)!.SetValue(outline, knowledge.Id);
            outline.RefreshContent();
            Pump();
            var knowledgeHosts = (System.Collections.IDictionary)typeof(OutlineWindow).GetField("_knowledgeHosts", Private)!.GetValue(outline)!;
            var outlineKnowledge = knowledgeHosts[knowledge.Id]!;
            var outlineQuick = (TextBox)viewType.GetField("_input", Private)!.GetValue(outlineKnowledge)!;
            var outlineTree = (ListBox)viewType.GetField("_treeList", Private)!.GetValue(outlineKnowledge)!;
            var paperTree = (ListBox)viewType.GetField("_treeList", Private)!.GetValue(knowledgeView)!;
            quick.Text = "Desktop draft";
            outlineQuick.Text = "Outline knowledge recording";
            viewType.GetMethod("Submit", Private)!.Invoke(outlineKnowledge, null);
            Pump();
            Check(quick.Text == "Desktop draft" && paperTree.Items.Count == outlineTree.Items.Count && paperTree.Items.Count == 2 &&
                knowledge.KnowledgeNodes.Any(node => node.Content == "Outline knowledge recording" &&
                    node.ParentId == null && node.Placement == KnowledgePlacements.Manual),
                "outline knowledge edits update the desktop tree and preserve its draft");
            outlineQuick.Text = "Outline draft";
            viewType.GetMethod("Undo", Private)!.Invoke(knowledgeView, null);
            Pump();
            Check(outlineQuick.Text == "Outline draft" && outlineTree.Items.Count == 1,
                "desktop knowledge undo updates the outline tree and preserves its draft");

            typeof(OutlineWindow).GetField("_selectedPaperId", Private)!.SetValue(outline, note.Id);
            outline.RefreshContent();
            var hosts = (Dictionary<string, Grid>)typeof(OutlineWindow).GetField("_noteHosts", Private)!.GetValue(outline)!;
            var outlineEditor = hosts[note.Id].Children.OfType<MarkdownTextBox>().Single();
            var originalText = outlineEditor.Text;
            outlineEditor.Document.Insert(outlineEditor.Document.TextLength, " outline edit");
            var undoStack = outlineEditor.Document.UndoStack;
            typeof(OutlineWindow).GetField("_notePreviewMode", Private)!.SetValue(outline, true);
            outline.RefreshContent();
            Check(ReferenceEquals(outlineEditor, hosts[note.Id].Children.OfType<MarkdownTextBox>().Single()), "outline editing and preview use one editor");
            Check(outlineEditor.IsPreviewMode && ReferenceEquals(outlineEditor.Document.UndoStack, undoStack) && undoStack.CanUndo, "preview retains undo history");
            controller.State.Theme = "dark"; Theme.Invalidate(); outline.RefreshThemeAndContent();
            Check(ReferenceEquals(outlineEditor, hosts[note.Id].Children.OfType<MarkdownTextBox>().Single()), "theme change retains outline editor");
            undoStack.Undo();
            Check(outlineEditor.Text == originalText, "undo works after preview and theme change");
            undoStack.Redo();
            outline.Close();
            controller.State.WindowDisplayMode = WindowDisplayModes.Cards;
            controller.ShowPaper(todo, activate: false);
            Pump();
            var desktopIncoming = new AppState { Papers = [
                new() { Id = todo.Id, DesktopVisibility = new(false, 100), DesktopPosition = new(0.8, 0.7, 100) }
            ] };
            desktopIncoming.Papers[0].UpdatedAt = 0;
            controller.ApplySyncMergeResult(DataMergeEngine.Merge(controller.State, desktopIncoming).MergedState);
            Pump();
            Check(!todoWindow.IsVisible && !todo.IsVisible, "cloud layout hides the existing paper window");
            var hiddenPosition = new Point(todo.X, todo.Y);
            desktopIncoming.Papers[0].DesktopVisibility = new(true, 101);
            controller.ApplySyncMergeResult(DataMergeEngine.Merge(controller.State, desktopIncoming).MergedState);
            Pump();
            Check(todoWindow.IsVisible && Math.Abs(todoWindow.Left - hiddenPosition.X) < 1 && Math.Abs(todoWindow.Top - hiddenPosition.Y) < 1,
                "cloud layout reopens the same paper window at the resolved position");
            var tray = (ContextMenu)typeof(AppController).GetMethod("CreateTrayMenu", Private)!.Invoke(controller, null)!;
            typeof(AppController).GetField("_trayMenu", Private)!.SetValue(controller, tray);
            typeof(AppController).GetMethod("RebuildTrayMenu", Private)!.Invoke(controller, null);
            var groups = tray.Items.OfType<MenuItem>().Where(i => i.HasItems).ToList();
            Check(groups.Count == 3 && groups.Sum(group => group.Items.Count) == controller.State.Papers.Count,
                "tray menu groups all papers by type");
            var longTitle = "长标题" + new string('文', 100);
            controller.UpdatePaperTitle(todo, longTitle);
            controller.SaveNow(sync: true, notifySync: false);
            var reloaded = controller.Store.DeserializeState(File.ReadAllText(controller.Store.FilePath))!;
            Check(reloaded.Papers.Single(p => p.Id == todo.Id).Title == longTitle &&
                controller.PaperCapsuleTitle(todo).EndsWith("…"), "capsule truncation preserves the full title on disk");

            todoWindow.Activate();
            var panel = (StackPanel)typeof(PaperWindow).GetField("_todoPanel", Private)!.GetValue(todoWindow)!;
            typeof(PaperWindow).GetMethod("BeginAppendDraft", Private)!.Invoke(todoWindow, null);
            Pump();
            var draftBox = (TextBox)System.Windows.Input.Keyboard.FocusedElement;
            draftBox.Text = "   ";
            Check(todo.Items.Count == 2, "empty plus drafts never enter the data model");
            typeof(PaperWindow).GetMethod("SaveAndFinishEditing", Private)!.Invoke(todoWindow, null);
            Pump();
            Check(!draftBox.IsKeyboardFocusWithin && panel.Children.Count == 3, "save ends editing and removes an empty draft");
            FindControl<CheckBox>(panel.Children[0])!.IsChecked = true;
            Pump();
            Check(panel.Children.Count == 4 && panel.Children[2] is TextBlock &&
                Equals(((Border)panel.Children[3]).Tag, "item"), "completed rows appear below the add button and count");
            typeof(PaperWindow).GetMethod("Undo", Private)!.Invoke(todoWindow, null);
            Pump();
            Check(panel.Children.Count == 3 && todo.Items.All(i => !i.Done), "one undo restores the original group");
            typeof(PaperWindow).GetMethod("Redo", Private)!.Invoke(todoWindow, null);
            Pump();
            FindControl<CheckBox>(panel.Children[3])!.IsChecked = false;
            Pump();
            Check(panel.Children.Count == 3, "unchecking the last completed row removes the heading");
            controller.State.UseCapsuleMode = true;
            todoWindow.SetCollapsedState(true, animate: false);
            Check(todo.IsCollapsed, "the todo paper collapses");
            controller.TogglePaperVisibility(todo);
            Pump();
            Check(!todo.IsVisible && !todoWindow.HasVisibleSurface, "hiding a capsule does not reopen its window");

            noteWindow.CloseForReal(); todoWindow.CloseForReal(); knowledgeWindow.CloseForReal();
            Pump();
            var fixture = new AppState { Papers = new() { note, todo }, SyncS3SecretKey = "test-secret-must-not-leak" };
            File.WriteAllText(Path.Combine(output, "cross-platform-fixture.json"), SyncProtocol.Serialize(fixture));
            var roundtrip = Path.Combine(output, "phone-roundtrip.json");
            if (File.Exists(roundtrip))
            {
                var phone = SyncProtocol.Deserialize(File.ReadAllText(roundtrip));
                var merged = DataMergeEngine.Merge(fixture, phone).MergedState;
                Check(merged.Papers.Single(p => p.Id == "note").NoteCanvasElements.Count == 1, "actual phone roundtrip retains canvas");
                Check(merged.Papers.Single(p => p.Id == "todo").Items.Single(i => i.Id == "item").TodoColumnWidths.SequenceEqual(new[] { 0.3, 0.7 }), "actual phone roundtrip retains column widths");
            }
            return 0;
        }
        catch (Exception error) { Console.Error.WriteLine(error); return 1; }
        finally { app.Shutdown(); }
    }
}
