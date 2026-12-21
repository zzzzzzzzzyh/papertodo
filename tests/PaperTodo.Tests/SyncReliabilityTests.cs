using System.Text.Json;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace PaperTodo.Tests;

[TestClass]
public class SyncReliabilityTests
{
    [TestMethod]
    public void SizeSurvivesLegacyPeersAndLongTitlesRoundTrip()
    {
        var title = "跨设备" + new string('文', 100) + "📝";
        var local = new AppState { Papers = [new() { Id = "n", Title = title, UpdatedAt = 90 }] };
        var tracker = new SyncChangeTracker();
        tracker.Capture(local);
        local.Papers[0].DesktopSize = new(450, 530, 42);
        Assert.IsTrue(tracker.Update(local));
        Assert.AreEqual(90L, local.Papers[0].UpdatedAt);
        var wire = SyncProtocol.Deserialize(SyncProtocol.Serialize(local));
        var older = new AppState { Papers = [new() { Id = "n", Title = title[..6], UpdatedAt = 10 }] };
        var received = DataMergeEngine.Merge(older, wire).MergedState.Papers.Single();
        Assert.AreEqual((450d, 530d), (received.Width, received.Height));
        Assert.AreEqual(title, received.Title);
        Assert.IsNull(older.Papers[0].DesktopSize);
        Assert.AreEqual(local.Papers[0].DesktopSize,
            DataMergeEngine.Merge(local, older).MergedState.Papers.Single().DesktopSize);
    }

    [TestMethod]
    public void DesktopLayoutMergesSeparatelyAndResolvesAgainstTheReceivingWorkArea()
    {
        var localPaper = new PaperData { Id = "note", Title = "local edit", UpdatedAt = 90, Width = 280, Height = 360 };
        var local = new AppState { Papers = [localPaper] };
        var tracker = new SyncChangeTracker();
        tracker.Capture(local);
        localPaper.IsVisible = false;
        Assert.IsTrue(tracker.Update(local));
        Assert.AreEqual(90L, localPaper.UpdatedAt);
        Assert.AreEqual(false, localPaper.DesktopVisibility!.Visible);

        var original = new System.Windows.Rect(0, 0, 1920, 1040);
        var receiver = new System.Windows.Rect(-1280, 40, 1280, 760);
        localPaper.X = 820;
        localPaper.Y = 340;
        var placement = PaperDesktopPosition.Capture(original, localPaper, 50);
        Assert.IsTrue(placement.IsValid());
        var incoming = SyncProtocol.Deserialize(SyncProtocol.Serialize(new AppState { Papers = [
            new PaperData { Id = "note", Title = "old title", UpdatedAt = 40,
                DesktopVisibility = new(true, 40), DesktopPosition = placement }
        ] }));
        var merged = DataMergeEngine.Merge(local, incoming).MergedState;
        var paper = merged.Papers.Single();
        Assert.AreEqual("local edit", paper.Title);
        Assert.IsFalse(paper.IsVisible);
        Assert.AreEqual(placement, paper.DesktopPosition);
        Assert.IsNull(localPaper.DesktopPosition);
        Assert.AreEqual(820d, paper.X);
        var mapped = placement.Resolve(receiver, paper);
        Assert.AreEqual(-780d, mapped.X, 0.001);
        Assert.AreEqual(240d, mapped.Y, 0.001);
        Assert.AreEqual(SyncProtocol.Serialize(merged), SyncProtocol.Serialize(DataMergeEngine.Merge(incoming, local).MergedState));
        using var json = JsonDocument.Parse(SyncProtocol.Serialize(merged));
        var wire = json.RootElement.GetProperty("papers")[0];
        Assert.IsFalse(wire.TryGetProperty("x", out _));
        Assert.IsFalse(wire.TryGetProperty("width", out _));
        Assert.IsFalse(wire.TryGetProperty("isVisible", out _));
    }

    [TestMethod]
    public void PaperOrderDoesNotChangeCapsuleQueueOrOverwriteOfflineEdits()
    {
        var first = new PaperData { Id = "z", UpdatedAt = 10, X = 333 };
        var second = new PaperData { Id = "a", UpdatedAt = 10 };
        var local = new AppState { Papers = [first, second] };
        PaperOrdering.InitializeMissing(local.Papers);
        Assert.AreEqual(first, PaperOrdering.Display(local.Papers)[0]);
        var remote = SyncProtocol.Deserialize(SyncProtocol.Serialize(local));
        var tracker = new SyncChangeTracker();
        tracker.Capture(remote);
        PaperOrdering.Commit(PaperOrdering.Display(remote.Papers).AsEnumerable().Reverse().ToList());
        tracker.Update(remote);
        Assert.IsTrue(remote.Papers.All(p => p.UpdatedAt == 10));
        first.Content = "offline edit";
        first.UpdatedAt = 20;
        var merged = DataMergeEngine.Merge(local, SyncProtocol.Deserialize(SyncProtocol.Serialize(remote)));
        Assert.IsTrue(merged.HasChangesToLocal);
        Assert.IsTrue(merged.HasChangesToRemote);
        SyncProtocol.Apply(local, merged.MergedState);
        Assert.AreSame(first, local.Papers[0]);
        Assert.AreSame(second, PaperOrdering.Display(local.Papers)[0]);
        Assert.AreEqual(333d, first.X);
        Assert.AreEqual("offline edit", first.Content);
        Assert.AreEqual(2L, PaperOrdering.Next(local.Papers));
        Assert.IsFalse(DataMergeEngine.Merge(local, remote).HasChangesToLocal);
    }

    [TestMethod]
    public void SimultaneousMovesChooseOneCompleteOrderAndLegacyUpdatesKeepIt()
    {
        var left = new AppState { Papers = [
            new() { Id = "a", PaperOrder = 1, PaperOrderUpdatedAt = 5, UpdatedAt = 10 },
            new() { Id = "b", PaperOrder = 0, PaperOrderUpdatedAt = 5, UpdatedAt = 10 }] };
        var right = SyncProtocol.Clone(left);
        right.Papers[0].PaperOrder = 0;
        right.Papers[1].PaperOrder = 1;
        var merged = DataMergeEngine.Merge(left, right).MergedState;
        Assert.AreEqual(SyncProtocol.Serialize(merged), SyncProtocol.Serialize(DataMergeEngine.Merge(right, left).MergedState));
        CollectionAssert.AreEqual(new long?[] { 0, 1 }, merged.Papers.Select(p => p.PaperOrder).ToArray());
        var legacy = SyncProtocol.Deserialize("""{"papers":[{"id":"b","title":"old client","updatedAt":40}]}""");
        var paper = DataMergeEngine.Merge(legacy, merged).MergedState.Papers.Single(p => p.Id == "b");
        Assert.AreEqual(1L, paper.PaperOrder);
        Assert.AreEqual("old client", paper.Title);
    }

    [TestMethod]
    public void SyncTriggersStayLocalAndOnlySharedEditsNotify()
    {
        var state = JsonSerializer.Deserialize<AppState>("{}", SyncProtocol.JsonOptions)!;
        Assert.IsTrue(state.SyncOnOpen && state.SyncOnChange);
        var paper = new PaperData { Id = "test" };
        state.Papers.Add(paper);
        var tracker = new SyncChangeTracker();
        tracker.Capture(state);
        state.SyncOnOpen = false;
        state.SyncOnChange = false;
        paper.X += 30;
        Assert.IsFalse(tracker.Update(state));
        var restored = SyncProtocol.Clone(state);
        Assert.IsFalse(restored.SyncOnOpen || restored.SyncOnChange);
        Assert.IsFalse(SyncProtocol.Serialize(state).Contains("syncOn"));
        paper.Title = "updated";
        Assert.IsTrue(tracker.Update(state));
        Assert.IsFalse(tracker.Update(state));
        paper.PaperOrder = 1;
        Assert.IsTrue(tracker.Update(state));
        state.Papers.Clear();
        Assert.IsTrue(tracker.Update(state));
    }

    [TestMethod]
    public void SharedPayloadExcludesCredentialsAndDeviceLayout()
    {
        var state = new AppState { SyncWebDavPassword = "private", SyncS3SecretKey = "private", SyncCustomToken = "private",
            Papers = new() { new() { Id = "p", X = 777, Content = "body" } } };
        var json = SyncProtocol.Serialize(state);
        using var doc = JsonDocument.Parse(json);
        Assert.IsFalse(json.Contains("private"));
        Assert.IsFalse(doc.RootElement.GetProperty("papers")[0].TryGetProperty("x", out _));
        Assert.AreEqual("body", SyncProtocol.Deserialize(json).Papers[0].Content);
    }

    [TestMethod]
    public void ApplyingMergePreservesPaperAndItemReferences()
    {
        var item = new PaperItem { Id = "i", Text = "old", UpdatedAt = 10 };
        var paper = new PaperData { Id = "p", Content = "old", UpdatedAt = 10, X = 345, Items = new() { item } };
        var local = new AppState { Papers = new() { paper } };
        var remote = SyncProtocol.Clone(local);
        remote.Papers[0].Content = "remote";
        remote.Papers[0].UpdatedAt = 20;
        remote.Papers[0].Items[0].Text = "remote";
        remote.Papers[0].Items[0].UpdatedAt = 20;
        SyncProtocol.Apply(local, DataMergeEngine.Merge(local, remote).MergedState);
        Assert.AreSame(paper, local.Papers[0]);
        Assert.AreSame(item, local.Papers[0].Items[0]);
        paper.Content = "edited after merge";
        item.Text = "edited after merge";
        var saved = SyncProtocol.Deserialize(SyncProtocol.Serialize(local));
        Assert.AreEqual("edited after merge", saved.Papers[0].Content);
        Assert.AreEqual("edited after merge", saved.Papers[0].Items[0].Text);
        Assert.AreEqual(345, paper.X);
    }

    [TestMethod]
    public void MissingLegacyFieldsDoNotDeleteCanvasOrColumnWidths()
    {
        var local = new AppState { Papers = new() { new() { Id = "p", UpdatedAt = 10,
            NoteCanvasElements = new() { new() { Text = "important" } },
            Items = new() { new() { Id = "i", UpdatedAt = 10, TodoColumnWidths = new() { 0.3, 0.7 } } } } } };
        var remote = SyncProtocol.Deserialize("""{"papers":[{"id":"p","content":"phone","updatedAt":20,"items":[{"id":"i","done":true,"updatedAt":20}]}]}""");
        var merged = DataMergeEngine.Merge(local, remote).MergedState.Papers[0];
        Assert.AreEqual("phone", merged.Content);
        Assert.AreEqual("important", merged.NoteCanvasElements.Single().Text);
        CollectionAssert.AreEqual(new[] { 0.3, 0.7 }, merged.Items[0].TodoColumnWidths);
    }

    [TestMethod]
    public void ExplicitEmptyAndNullFieldsDoDeleteContent()
    {
        var local = new AppState { Papers = new() { new() { Id = "p", UpdatedAt = 10,
            NoteCanvasElements = new() { new() { Text = "removed" } },
            Items = new() { new() { Id = "i", UpdatedAt = 10, LinkedNoteId = "n" } } } } };
        var remote = SyncProtocol.Deserialize("""{"papers":[{"id":"p","noteCanvasElements":[],"updatedAt":20,"items":[{"id":"i","linkedNoteId":null,"updatedAt":20}]}]}""");
        var merged = DataMergeEngine.Merge(local, remote).MergedState.Papers[0];
        Assert.AreEqual(0, merged.NoteCanvasElements.Count);
        Assert.IsNull(merged.Items[0].LinkedNoteId);
    }

    [TestMethod]
    public void ItemOnlyChangesAndTombstonesAreDetectedWithoutMutatingInputs()
    {
        var a = new AppState { Papers = new() { new() { Id = "p", UpdatedAt = 10,
            Items = new() { new() { Id = "i", Text = "new", UpdatedAt = 20 } } } } };
        var b = SyncProtocol.Clone(a); b.Papers[0].Items[0].Text = "old"; b.Papers[0].Items[0].UpdatedAt = 10;
        var before = SyncProtocol.Serialize(b);
        var merged = DataMergeEngine.Merge(a, b);
        Assert.IsTrue(merged.HasChangesToRemote);
        Assert.AreEqual(before, SyncProtocol.Serialize(b));
        a.SyncTombstones.Add(new() { Id = "ancient", Type = "paper", DeletedAt = 1 });
        Assert.IsTrue(DataMergeEngine.Merge(a, b).MergedState.SyncTombstones.Any(t => t.Id == "ancient"));
    }

    [TestMethod]
    public void EqualTimestampsConvergeAndUnknownFieldsSurvive()
    {
        var a = SyncProtocol.Deserialize("""{"papers":[{"id":"p","content":"中文😀","updatedAt":10,"future":{"value":1}}]}""");
        var b = SyncProtocol.Deserialize("""{"papers":[{"id":"p","content":"other","updatedAt":10}]}""");
        var ab = DataMergeEngine.Merge(a, b).MergedState;
        var ba = DataMergeEngine.Merge(b, a).MergedState;
        Assert.AreEqual(SyncProtocol.Serialize(ab), SyncProtocol.Serialize(ba));
        Assert.IsTrue(SyncProtocol.Serialize(ab).Contains("future"));
    }

    [TestMethod]
    public void SaveBoundaryTracksTitlesDueTimesColumnsAndDeletionsButNotGeometry()
    {
        var state = new AppState { Papers = new() { new() { Id = "p", UpdatedAt = 10,
            Items = new() { new() { Id = "i", UpdatedAt = 10 } } } } };
        var tracker = new SyncChangeTracker(); tracker.Capture(state);
        state.Papers[0].X = 800; tracker.Update(state);
        Assert.AreEqual(10, state.Papers[0].UpdatedAt);
        state.Papers[0].Title = "changed";
        state.Papers[0].Items[0].DueAtLocal = "2027-01-01T09:00:00";
        state.Papers[0].Items[0].TodoExtraColumns.Add("new column");
        tracker.Update(state);
        Assert.IsTrue(state.Papers[0].UpdatedAt > 10);
        var itemTime = state.Papers[0].Items[0].UpdatedAt;
        Assert.IsTrue(itemTime > 10);
        state.Papers[0].Items.Clear(); tracker.Update(state);
        Assert.IsTrue(state.SyncTombstones.Single().DeletedAt > itemTime);
    }
}
