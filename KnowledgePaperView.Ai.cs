using System.IO;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;

namespace PaperTodo;

internal sealed partial class KnowledgePaperView
{
    private CancellationTokenSource? _aiWork;

    private void ShowSettings()
    {
        if (TryRaiseDialog()) return;
        var old = _device.Preferences;
        var fields = new StackPanel();
        var literal = Check(fields, "KnowledgeLiteral", old.Literal);
        var semantic = Check(fields, "KnowledgeSemantic", old.Semantic);
        var downloaded = Label(_device.Embeddings.Installed ? Strings.Get("KnowledgeModelInstalled") : Strings.Get("KnowledgeModelMissing"), true);
        fields.Children.Add(downloaded);
        var modelActions = new WrapPanel();
        fields.Children.Add(modelActions);
        var auto = Check(fields, "KnowledgeAutoPlace", old.AutomaticPlacement);
        var ai = Check(fields, "KnowledgeAiEnabled", old.AiEnabled);
        fields.Children.Add(Label(Strings.Get("KnowledgeAiDisclosure"), true));
        fields.Children.Add(Label(Strings.Get("KnowledgeProvider"), true));
        var provider = Choice(fields, [("openai", "KnowledgeProviderOpenAi"), ("deepseek", "KnowledgeProviderDeepSeek"), ("ollama", "KnowledgeProviderOllama")], old.Provider);
        var endpoint = Field(fields, "KnowledgeEndpoint", old.Endpoint, 1);
        var serviceModel = Field(fields, "KnowledgeServiceModel", old.Model, 1);
        provider.SelectionChanged += (_, _) =>
        {
            if (Mode(provider) == "deepseek")
            {
                endpoint.Text = "https://api.deepseek.com/v1";
                serviceModel.Text = "deepseek-flash";
            }
            else if (Mode(provider) == "ollama")
            {
                endpoint.Text = "http://localhost:11434";
                serviceModel.Clear();
            }
            else
            {
                endpoint.Clear();
                serviceModel.Clear();
            }
        };
        fields.Children.Add(Label(Strings.Get("KnowledgeKey"), true));
        var key = new PasswordBox { Margin = new Thickness(3, 1, 3, 7), Padding = new Thickness(5),
            Background = Theme.SurfaceBrush, Foreground = Theme.TextBrush, BorderBrush = Theme.PaperBorderBrush };
        AutomationProperties.SetName(key, Strings.Get("KnowledgeKey"));
        fields.Children.Add(key);
        var clear = Check(fields, "KnowledgeClearKey", false);
        var status = Label("", true);
        var actions = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Right };
        var draftVerified = old.ConnectionVerified;
        var verifiedIdentity = ConnectionId(old);
        CancellationTokenSource? operation = null;
        var window = CreateDialog("KnowledgeSettings", fields);

        KnowledgePreferences Draft()
        {
            var value = new KnowledgePreferences
            {
                Literal = literal.IsChecked == true, Semantic = semantic.IsChecked == true,
                AutomaticPlacement = auto.IsChecked == true, AiEnabled = ai.IsChecked == true,
                Provider = Mode(provider), Endpoint = endpoint.Text.Trim(), Model = serviceModel.Text.Trim(),
                Views = old.Views
            };
            var sameService = value.Provider == old.Provider && value.Endpoint.TrimEnd('/') == old.Endpoint.TrimEnd('/');
            value.ProtectedKey = clear.IsChecked == true ? "" : key.Password.Length > 0
                ? KnowledgeCredentials.Protect(key.Password) : sameService ? old.ProtectedKey : "";
            // DPAPI ciphertext is randomized. Use the live form's clear value only in-memory for
            // the equality check, then discard it when the dialog closes.
            value.ConnectionVerified = draftVerified && verifiedIdentity == ConnectionId(value);
            return value;
        }

        string ConnectionId(KnowledgePreferences value)
        {
            var fingerprint = clear.IsChecked == true ? "\0" : key.Password.Length > 0
                ? Convert.ToHexString(SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(key.Password))) : value.ProtectedKey;
            return $"{value.Provider}\0{value.Endpoint}\0{value.Model}\0{fingerprint}";
        }

        modelActions.Children.Add(Button("KnowledgeDownloadModel", async () =>
        {
            if (operation != null) return;
            var current = new CancellationTokenSource();
            operation = current;
            try
            {
                await _device.Embeddings.InstallAsync(
                    new Progress<int>(percentage => downloaded.Text = Strings.Format("KnowledgeDownloadProgress", percentage)), current.Token);
                downloaded.Text = Strings.Get("KnowledgeModelInstalled");
            }
            catch (OperationCanceledException)
            {
                downloaded.Text = Strings.Get("KnowledgeCanceled");
            }
            catch (Exception ex) when (IsServiceFailure(ex))
            {
                downloaded.Text = Strings.Get("KnowledgeDownloadFailed");
            }
            finally { operation = null; current.Dispose(); }
        }));
        modelActions.Children.Add(Button("KnowledgeUninstallModel", async () =>
        {
            if (operation != null) { operation.Cancel(); return; }
            try
            {
                await _device.Embeddings.UninstallAsync();
                downloaded.Text = Strings.Get("KnowledgeModelMissing");
                semantic.IsChecked = false;
            }
            catch (Exception ex) when (IsServiceFailure(ex)) { downloaded.Text = Strings.Get("KnowledgeDownloadFailed"); }
        }));
        modelActions.Children.Add(Button("KnowledgeCancel", () => operation?.Cancel()));
        fields.Children.Add(Button("KnowledgeTestConnection", async () =>
        {
            if (operation != null) return;
            var current = new CancellationTokenSource(TimeSpan.FromSeconds(45));
            operation = current;
            try
            {
                var draft = Draft();
                var tested = ConnectionId(draft);
                status.Text = Strings.Get("KnowledgeTesting");
                draftVerified = await KnowledgeAi.TestAsync(draft, current.Token);
                verifiedIdentity = tested;
                status.Text = Strings.Get(draftVerified ? "KnowledgeTestSucceeded" : "KnowledgeAiInvalid");
            }
            catch (Exception ex) when (IsServiceFailure(ex) || ex is OperationCanceledException)
            {
                draftVerified = false;
                status.Text = ServiceFailureText(ex, current.IsCancellationRequested);
            }
            finally { operation = null; current.Dispose(); }
        }));
        fields.Children.Add(status);
        actions.Children.Add(Button("KnowledgeApply", () =>
        {
            if (operation != null) return;
            try
            {
                var value = Draft();
                if (value.AiEnabled && !value.ConnectionVerified)
                {
                    status.Text = Strings.Get("KnowledgeTestRequired");
                    return;
                }
                if (!_device.Save(value))
                {
                    status.Text = Strings.Get("KnowledgeSaveFailed");
                    return;
                }
                if (!value.AiEnabled) _aiWork?.Cancel();
                window.Close();
            }
            catch (Exception ex) when (IsServiceFailure(ex)) { status.Text = Strings.Get("KnowledgeSaveFailed"); }
        }));
        actions.Children.Add(Button("KnowledgeCancel", window.Close));
        fields.Children.Add(actions);
        window.Closing += (_, _) => operation?.Cancel();
        window.Closed += (_, _) => RefreshData();
        ShowOwnedDialog(window);
    }

    private static CheckBox Check(StackPanel parent, string key, bool value)
    {
        var box = new CheckBox { Content = Strings.Get(key), IsChecked = value, Foreground = Theme.TextBrush, Margin = new Thickness(3, 2, 3, 5) };
        parent.Children.Add(box);
        return box;
    }

    private static ComboBox Choice(StackPanel parent, (string Value, string Key)[] choices, string selected)
    {
        var box = new ComboBox { Margin = new Thickness(3, 1, 3, 5) };
        foreach (var (value, key) in choices)
            box.Items.Add(new ComboBoxItem { Content = Strings.Get(key), Tag = value, IsSelected = value == selected });
        if (box.SelectedIndex < 0) box.SelectedIndex = 0;
        parent.Children.Add(box);
        return box;
    }

    private static string Mode(ComboBox choice) => ((ComboBoxItem)choice.SelectedItem).Tag.ToString()!;

    private void OrganizeSelected() => OpenOrganizationPicker(_state.Selected);

    private void OrganizeBranch(KnowledgeNode branch) => OpenOrganizationPicker(branch.Id);

    private void OrganizePending() => OpenOrganizationPicker(preferPending: true);

    private ListBox BranchList(double height)
    {
        var list = new ListBox { MinHeight = 100, MaxHeight = height, Background = Theme.SurfaceBrush, Foreground = Theme.TextBrush };
        list.Resources[SystemColors.HighlightBrushKey] = Theme.SelectionBrush;
        list.Resources[SystemColors.HighlightTextBrushKey] = Theme.TextBrush;
        list.Resources[SystemColors.InactiveSelectionHighlightBrushKey] = Theme.SelectionBrush;
        list.Resources[SystemColors.InactiveSelectionHighlightTextBrushKey] = Theme.TextBrush;
        return list;
    }

    private void OpenOrganizationPicker(string? initialId = null, bool preferPending = false)
    {
        if (_paper.KnowledgeNodes.Count == 0) return;
        if (!_device.Preferences.AiEnabled || !_device.Preferences.ConnectionVerified)
        {
            Notice(Strings.Get("KnowledgeTestRequired"), ("KnowledgeSettings", ShowSettings));
            return;
        }

        var snapshot = _tree;
        var fields = new StackPanel();
        fields.Children.Add(Label(Strings.Get("KnowledgeBranchDisclosure"), true));
        var picker = new TreeView { MinHeight = 130, MaxHeight = 320, Background = Theme.SurfaceBrush, Foreground = Theme.TextBrush };
        picker.Resources[SystemColors.HighlightBrushKey] = Theme.SelectionBrush;
        picker.Resources[SystemColors.HighlightTextBrushKey] = Theme.TextBrush;
        picker.Resources[SystemColors.InactiveSelectionHighlightBrushKey] = Theme.SelectionBrush;
        picker.Resources[SystemColors.InactiveSelectionHighlightTextBrushKey] = Theme.TextBrush;
        fields.Children.Add(picker);

        TreeViewItem Item(string text, KnowledgeNode? node, IEnumerable<KnowledgeNode> children)
        {
            var item = new TreeViewItem { Header = text, Tag = node, Foreground = Theme.TextBrush };
            if (children.Any())
            {
                item.Items.Add(new TreeViewItem());
                item.Collapsed += (_, e) =>
                {
                    if (!ReferenceEquals(e.OriginalSource, item)) return;
                    foreach (var child in item.Items.OfType<TreeViewItem>())
                        child.IsExpanded = false;
                };
                item.Expanded += (_, e) =>
                {
                    if (!ReferenceEquals(e.OriginalSource, item) || item.Items[0] is TreeViewItem { Header: not null }) return;
                    item.Items.Clear();
                    foreach (var child in children)
                        item.Items.Add(Item(child.DisplayText, child, snapshot.Children(child.Id)));
                };
            }
            return item;
        }

        var root = Item(_controller.PaperTitleText(_paper), null, snapshot.Children(null));
        var pending = Item(Strings.Get("KnowledgePendingScope"), null, snapshot.PendingNodes);
        picker.Items.Add(root);
        if (snapshot.PendingNodes.Count > 0) picker.Items.Add(pending);
        root.IsExpanded = true;
        root.IsSelected = true;
        if (preferPending && snapshot.PendingNodes.Count > 0)
        {
            pending.IsExpanded = true;
            pending.IsSelected = true;
        }
        else if (initialId != null && snapshot.Nodes.TryGetValue(initialId, out var initial))
        {
            var branch = snapshot.InPendingGroup(initial) ? pending : root;
            foreach (var ancestor in snapshot.Ancestors(initial).Reverse().Append(initial))
            {
                branch.IsExpanded = true;
                var next = branch.Items.OfType<TreeViewItem>().FirstOrDefault(item => item.Tag is KnowledgeNode node && node.Id == ancestor.Id);
                if (next == null) break;
                branch = next;
            }
            branch.IsExpanded = true;
            branch.IsSelected = true;
        }

        var request = Field(fields, "KnowledgeOrganizationRequest", "", 2);
        ShowDialog("KnowledgeAiOrganize", fields, "KnowledgeAiOrganize", () =>
        {
            var choice = picker.SelectedItem as TreeViewItem;
            if (choice == null) return false;
            if (!ReferenceEquals(snapshot, _tree))
            {
                DialogNotice("KnowledgeStale");
                return false;
            }
            var branch = choice.Tag as KnowledgeNode;
            var hasChildren = branch != null && _tree.Children(branch.Id).Count > 0;
            IEnumerable<KnowledgeNode> scope = branch != null
                ? _tree.Branch(branch).Skip(hasChildren ? 1 : 0)
                : ReferenceEquals(choice, pending) ? _tree.PendingNodes.SelectMany(_tree.Branch) : _tree.Nodes.Values;
            var nodes = scope.ToArray();
            if (nodes.Length == 0) return false;
            _ = RequestAiAsync(nodes, hasChildren ? branch?.Id : null, request.Text.Trim());
            return true;
        });
    }

    private static bool SameRecordedNode(KnowledgeNode saved, KnowledgeNode live) =>
        KnowledgeHistory.SameText(saved, live) && KnowledgeHistory.SameMove(saved, live) &&
        KnowledgeHistory.SameVersion(saved.TextVersion, live.TextVersion) &&
        KnowledgeHistory.SameVersion(saved.MoveVersion, live.MoveVersion);

    private async Task ClassifyRecordedNodeAsync(KnowledgeNode node)
    {
        var settings = _device.Preferences;
        if (!settings.AiEnabled || !settings.ConnectionVerified) return;
        var recorded = KnowledgeHistory.Copy(node);
        using var deadline = new CancellationTokenSource(TimeSpan.FromMinutes(1));
        Notice(Strings.Get("KnowledgeAnalysing"));
        try
        {
            var matches = await SelectAiCandidates(node, deadline.Token);
            if (!StillCurrent()) return;
            var destinations = matches.Select(KnowledgeHistory.Copy).ToArray();
            var candidates = destinations.Select((parent, index) => new KnowledgeAi.Candidate(
                (index + 1).ToString(System.Globalization.CultureInfo.InvariantCulture),
                LimitExcerpt(NodePath(parent), 300), LimitExcerpt(parent.Text, 150))).ToArray();
            var chosen = await KnowledgeAi.ClassifyAsync(settings, recorded.Text, candidates, deadline.Token);
            if (!StillCurrent()) return;
            if (chosen == null)
            {
                if (_state.Selected == node.Id) Notice(Strings.Get("KnowledgeNoChanges"));
                return;
            }
            var destinationIndex = Array.FindIndex(candidates, candidate => candidate.Id == chosen);
            var target = destinations[destinationIndex];
            if (!_tree.Nodes.TryGetValue(target.Id, out var parent) || !SameRecordedNode(target, parent) ||
                LimitExcerpt(NodePath(parent), 300) != candidates[destinationIndex].Path ||
                _tree.InPendingGroup(parent) || !_tree.CanMove(node, parent))
            {
                if (_state.Selected == node.Id) Notice(Strings.Get("KnowledgeStale"), ("KnowledgeRetry", Retry));
                return;
            }
            if (!Commit(() => KnowledgeTree.Position(node, parent, KnowledgePlacements.Auto,
                    _tree.Children(parent.Id)), clearNotice: false)) return;
            if (_state.Selected == node.Id)
            {
                Locate(node.Id);
                Notice(Strings.Format("KnowledgePlaced", NodePath(parent)), ("KnowledgeUndo", Undo));
            }
        }
        catch (Exception ex) when (IsServiceFailure(ex) || ex is OperationCanceledException)
        {
            if (StillCurrent() && _state.Selected == node.Id)
                Notice(ServiceFailureText(ex, deadline.IsCancellationRequested), ("KnowledgeRetry", Retry));
        }

        bool StillCurrent() => ReferenceEquals(settings, _device.Preferences) && settings.AiEnabled &&
            _controller.State.Papers.Contains(_paper) && _tree.Nodes.TryGetValue(node.Id, out var live) &&
            ReferenceEquals(live, node) && SameRecordedNode(recorded, live);

        void Retry()
        {
            if (StillCurrent()) _ = ClassifyRecordedNodeAsync(node);
        }
    }

    private async Task RequestAiAsync(KnowledgeNode[] nodes, string? branchId, string request = "")
    {
        var settings = _device.Preferences;
        if (!settings.AiEnabled || !settings.ConnectionVerified) return;
        _aiWork?.Cancel();
        using var work = new CancellationTokenSource(TimeSpan.FromMinutes(3));
        _aiWork = work;
        var token = work.Token;
        var paperTitle = _paper.Title;
        var defaultParent = branchId ?? (nodes.Length == 1 && nodes[0].Placement != KnowledgePlacements.Pending ? nodes[0].ParentId : null);
        var snapshot = _paper.KnowledgeNodes.Select(KnowledgeHistory.Copy).ToDictionary(node => node.Id, StringComparer.Ordinal);
        Notice(Strings.Get("KnowledgeAnalysing"), ("KnowledgeCancel", work.Cancel));

        try
        {
            if (nodes.Length > KnowledgeAi.MaxSources || nodes.Any(node => !snapshot.ContainsKey(node.Id)))
            {
                Notice(Strings.Get("KnowledgeRangeTooLarge"));
                return;
            }
            var ids = nodes.Select((node, i) => (Key: $"s{i + 1}", Node: node.Id))
                .ToDictionary(item => item.Key, item => item.Node, StringComparer.Ordinal);
            var aliases = ids.ToDictionary(pair => pair.Value, pair => pair.Key, StringComparer.Ordinal);
            var inputs = ids.Select(pair =>
            {
                var node = snapshot[pair.Value];
                return new KnowledgeAi.Source(pair.Key, node.Text,
                    LimitExcerpt(NodePath(_tree.Nodes[node.Id], includeNode: false), 300),
                    snapshot.Values.Any(child => child.ParentId == node.Id),
                    node.ParentId == null ? null : aliases.GetValueOrDefault(node.ParentId),
                    _tree.InPendingGroup(node), node.Content.Length > 0 ? node.Content : null);
            }).ToArray();
            var title = defaultParent == null ? _controller.PaperTitleText(_paper) : NodePath(_tree.Nodes[defaultParent]);
            var scopeName = LimitExcerpt(title, 300);
            if (!KnowledgeAi.OrganizationFits(settings, inputs, [], scopeName, request))
            {
                Notice(Strings.Get("KnowledgeRangeTooLarge"));
                return;
            }
            var operations = await KnowledgeAi.OrganizeAsync(settings, inputs, [], token, scope: scopeName, request: request,
                onCorrection: () =>
                {
                    if (IsStale()) { work.Cancel(); return; }
                    Notice(Strings.Get("KnowledgeCorrecting"), ("KnowledgeCancel", work.Cancel));
                });
            if (IsStale()) { Stale(); return; }
            // Reuse sibling headings outside a single leaf's scope without sending them to the service.
            if (inputs.Length == 1 && operations.Any(op => op.Kind == "split") &&
                KnowledgeAi.Sections(inputs[0].Body ?? inputs[0].Text).Length > 0)
            {
                var siblings = _tree.Children(defaultParent).Where(n => n.Id != nodes[0].Id)
                    .ToLookup(n => n.Text.Trim(), StringComparer.OrdinalIgnoreCase);
                operations = operations.Where(op =>
                {
                    if (op.Kind != "add" || op.Results[0] is not { Parent: null, Id: { } alias, Text: { } name }) return true;
                    var matches = siblings[name].Take(2).ToArray();
                    if (matches.Length != 1) return true;
                    ids.Add(alias, matches[0].Id);
                    return false;
                }).ToArray();
            }
            if (operations.Length == 0) { Notice(Strings.Get("KnowledgeNoChanges")); return; }

            Notice(Strings.Get("KnowledgeAiReady"), ("KnowledgePreview", Preview));
            Preview();

            void Preview()
            {
                if (IsStale()) { Stale(); return; }
                ShowOrganizationPreview(operations, ids, defaultParent, IsStale);
            }
        }
        catch (Exception ex) when (IsServiceFailure(ex) || ex is OperationCanceledException)
        {
            if (_device.Preferences.AiEnabled && ReferenceEquals(_aiWork, work))
            {
                if (IsStale()) Stale();
                else Notice(ServiceFailureText(ex, false), ("KnowledgeRetry", Retry));
            }
        }
        finally
        {
            if (ReferenceEquals(_aiWork, work)) _aiWork = null;
        }

        bool IsStale() => !ReferenceEquals(settings, _device.Preferences) || !_paper.Title.Equals(paperTitle, StringComparison.Ordinal) ||
            !_controller.State.Papers.Contains(_paper) || snapshot.Count != _paper.KnowledgeNodes.Count ||
            _paper.KnowledgeNodes.Any(node => !snapshot.TryGetValue(node.Id, out var original) ||
                !KnowledgeHistory.SameText(node, original) || !KnowledgeHistory.SameMove(node, original) ||
                !KnowledgeHistory.SameVersion(node.TextVersion, original.TextVersion) ||
                !KnowledgeHistory.SameVersion(node.MoveVersion, original.MoveVersion));

        void Stale() => Notice(Strings.Get("KnowledgeStale"), ("KnowledgeRetry", Retry));

        void Retry()
        {
            if (branchId != null && _tree.Nodes.TryGetValue(branchId, out var branch))
            {
                OpenOrganizationPicker(branch.Id);
                return;
            }
            var latest = nodes.Select(node => _tree.Nodes.GetValueOrDefault(node.Id)).OfType<KnowledgeNode>().ToArray();
            if (latest.Length > 0) OpenOrganizationPicker(latest.Length == 1 ? latest[0].Id : null);
        }
    }

    private async Task<KnowledgeNode[]> SelectAiCandidates(KnowledgeNode source, CancellationToken token)
    {
        var index = SearchIndex;
        var tree = _tree;
        var sourceText = source.Text;
        var topic = source.DisplayText;
        var ranking = new Dictionary<string, double>(StringComparer.Ordinal);
        foreach (var query in new[] { topic, sourceText }.Distinct(StringComparer.Ordinal))
        {
            if (string.IsNullOrWhiteSpace(query)) continue;
            token.ThrowIfCancellationRequested();
            var literal = await Task.Run(() => index.Literal(query), token);
            IReadOnlyList<(string Id, string Excerpt)> semantic = [];
            if (_device.Embeddings.Enabled)
            {
                using var bounded = CancellationTokenSource.CreateLinkedTokenSource(token);
                bounded.CancelAfter(TimeSpan.FromSeconds(2));
                try { semantic = await _device.Embeddings.SearchAsync(_paper.Id, query, bounded.Token); }
                catch (OperationCanceledException) when (!token.IsCancellationRequested) { }
            }
            var hits = semantic.Count == 0 ? literal : index.Fuse(query, literal, semantic);
            for (var rank = 0; rank < hits.Count; rank++)
            {
                var candidate = tree.Nodes[hits[rank].Id];
                if (candidate.Id == source.Id || tree.InPendingGroup(candidate)) continue;
                var weight = 1.0 / (rank + 1);
                ranking[candidate.Id] = ranking.GetValueOrDefault(candidate.Id) + weight;
                // Include broad parent topics when individual passages match only a subtopic.
                foreach (var ancestor in tree.Ancestors(candidate))
                    if (ancestor.Id != source.Id)
                        ranking[ancestor.Id] = Math.Max(ranking.GetValueOrDefault(ancestor.Id), weight * 0.8);
            }
        }
        return tree.Nodes.Values.Where(node => node.Id != source.Id && !tree.InPendingGroup(node))
            .OrderByDescending(node => ranking.GetValueOrDefault(node.Id))
            .ThenByDescending(node => tree.Children(node.Id).Count > 0)
            .ThenBy(node => node.Id, StringComparer.Ordinal)
            .Take(KnowledgeAi.MaxCandidates).ToArray();
    }

    private static string LimitExcerpt(string text, int length)
    {
        if (text.Length <= length) return text;
        return text[..(char.IsLowSurrogate(text[length]) ? length - 1 : length)];
    }

    private static bool IsServiceFailure(Exception ex) => ex is HttpRequestException or IOException or InvalidDataException or JsonException or ArgumentException
        or KeyNotFoundException or InvalidOperationException or UnauthorizedAccessException or CryptographicException or Microsoft.ML.OnnxRuntime.OnnxRuntimeException;

    private static string ServiceFailureText(Exception ex, bool deadlineElapsed)
    {
        if (ex is HttpRequestException { StatusCode: { } status })
        {
            var key = (int)status switch
            {
                400 or 422 => "KnowledgeServiceRejected",
                401 or 403 => "KnowledgeServiceAuth",
                402 => "KnowledgeServiceBalance",
                404 => "KnowledgeServiceEndpoint",
                429 => "KnowledgeLimited",
                >= 500 => "KnowledgeServiceUnavailable",
                _ => "KnowledgeServiceRejected"
            };
            return $"{Strings.Get(key)} (HTTP {(int)status})";
        }
        return Strings.Get(ex switch
        {
            OperationCanceledException { InnerException: TimeoutException } => "KnowledgeServiceTimeout",
            OperationCanceledException => deadlineElapsed ? "KnowledgeServiceTimeout" : "KnowledgeCanceled",
            HttpRequestException => "KnowledgeAiConnectionFailed",
            JsonException json when json.Message is KnowledgeAi.Cycle or KnowledgeAi.Reference or KnowledgeAi.FormatError => json.Message,
            _ => "KnowledgeAiInvalid"
        });
    }
}
