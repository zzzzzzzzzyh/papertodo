using System.IO;
using System.Windows;

namespace PaperTodo;

public sealed partial class AppController
{
    private readonly Dictionary<string, KnowledgeHistory> _knowledgeHistories = new(StringComparer.Ordinal);
    private KnowledgeDevice? _knowledgeDevice;

    internal KnowledgeDevice KnowledgeDevice => _knowledgeDevice ??= new KnowledgeDevice(_store.FilePath);
    internal KnowledgeHistory KnowledgeHistoryFor(PaperData paper)
    {
        if (!_knowledgeHistories.TryGetValue(paper.Id, out var history))
            _knowledgeHistories.Add(paper.Id, history = new KnowledgeHistory());
        return history;
    }

    internal void RefreshKnowledgeViews(PaperData paper, KnowledgePaperView? source = null)
    {
        if (_windows.TryGetValue(paper.Id, out var window)) window.RefreshKnowledgeContent(source);
        _outlineWindow?.RefreshKnowledgeContent(paper, source);
    }

    private bool EnsureKnowledgeUpgradeBackup()
    {
        if (State.Papers.Any(p => p.Type == PaperTypes.Knowledge)) return true;
        try
        {
            _store.CreateKnowledgeUpgradeBackup(State);
            return true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Text.Json.JsonException or InvalidDataException)
        {
            MessageBox.Show(Strings.Get("KnowledgeBackupFailed"), Strings.Get("SaveFailureTitle"),
                MessageBoxButton.OK, MessageBoxImage.Warning);
            return false;
        }
    }

    internal bool CommitKnowledge(PaperData paper, Action mutation, bool recordUndo = true)
    {
        if (_isExiting || !State.Papers.Contains(paper)) return false;
        var nodes = paper.KnowledgeNodes.ToArray();
        var before = nodes.Select(KnowledgeHistory.Copy).ToArray();
        var conflicts = paper.KnowledgeConflicts.ToList();
        var paperTimes = State.Papers.Select(p => (Paper: p, Time: p.UpdatedAt)).ToArray();
        var itemTimes = State.Papers.SelectMany(p => p.Items).Select(i => (Item: i, Time: i.UpdatedAt)).ToArray();
        var tombstones = State.SyncTombstones.ToList();
        var tombstoneValues = tombstones.Select(t => (Tombstone: t, t.DeletedAt,
            DeleteVersion: new Dictionary<string, long>(t.DeleteVersion), RecoveryNodes: t.RecoveryNodes.ToList())).ToArray();
        bool changed;
        var tracker = _syncChanges.Clone();
        try
        {
            mutation();
            var originals = before.ToDictionary(node => node.Id, StringComparer.Ordinal);
            foreach (var node in paper.KnowledgeNodes.Where(node => node.PresentSyncFields != null))
            {
                var prior = originals.GetValueOrDefault(node.Id);
                if (prior == null || !KnowledgeHistory.SameText(prior, node))
                    node.PresentSyncFields!.UnionWith(["title", "content", "summary", "textVersion"]);
                if (prior == null || !KnowledgeHistory.SameMove(prior, node))
                    node.PresentSyncFields!.UnionWith(["parentId", "order", "placement", "moveVersion"]);
            }
            changed = tracker.Update(State);
            var json = _store.SerializeState(State);
            _store.SaveJsonSync(json, Interlocked.Increment(ref _saveVersion));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Text.Json.JsonException or InvalidDataException)
        {
            paper.KnowledgeNodes.Clear();
            for (var i = 0; i < nodes.Length; i++)
            {
                KnowledgeHistory.RestoreExact(nodes[i], before[i]);
                paper.KnowledgeNodes.Add(nodes[i]);
            }
            paper.KnowledgeConflicts = conflicts;
            foreach (var (value, time) in paperTimes) value.UpdatedAt = time;
            foreach (var (value, time) in itemTimes) value.UpdatedAt = time;
            foreach (var entry in tombstoneValues)
            {
                entry.Tombstone.DeletedAt = entry.DeletedAt;
                entry.Tombstone.DeleteVersion = entry.DeleteVersion;
                entry.Tombstone.RecoveryNodes = entry.RecoveryNodes;
            }
            State.SyncTombstones = tombstones;
            return false;
        }
        _saveTimer.Stop();
        _syncChanges = tracker;
        _hasShownSaveFailure = false;
        var remaining = paper.KnowledgeNodes.Select(node => node.Id).ToHashSet(StringComparer.Ordinal);
        var removed = before.Where(node => !remaining.Contains(node.Id)).Select(node => node.Id).ToArray();
        if (removed.Length > 0) KnowledgeDevice.Embeddings.Prune(paper.Id, removed);
        if (recordUndo) KnowledgeHistoryFor(paper).Track(before, paper.KnowledgeNodes);
        if (changed && State.SyncOnChange) SyncWorker?.NotifyLocalDataChanged();
        return true;
    }
}
