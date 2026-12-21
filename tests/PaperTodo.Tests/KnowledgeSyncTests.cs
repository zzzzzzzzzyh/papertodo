using System.Diagnostics;
using System.IO;
using System.Text.Json.Nodes;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace PaperTodo.Tests;

[TestClass]
public sealed class KnowledgeSyncTests
{
    private static AppState ParseNodes(string nodes) => SyncProtocol.Deserialize(
        """{"schemaVersion":2,"papers":[{"id":"knowledge","type":"knowledge","knowledgeNodes":""" +
        nodes + """}],"syncTombstones":[]}""", SyncChannel.Knowledge);

    [TestMethod]
    public void SeparateVersionGroupsMergeAndKeepLiveNodeIdentity()
    {
        var local = ParseNodes("""
            [{"id":"parent","placement":"manual"},{"id":"child","title":"edited","summary":"kept","textVersion":{"a":2},
            "moveVersion":{"a":1},"futureField":{"nested":[1,2]}}]
            """);
        var remote = ParseNodes("""
            [{"id":"child","title":"initial","textVersion":{"a":1},"moveVersion":{"a":1,"b":1},
            "parentId":"parent","placement":"manual","order":2048}]
            """);
        var original = local.Papers[0].KnowledgeNodes.Single(n => n.Id == "child");
        var before = SyncProtocol.Serialize(local);
        var merge = DataMergeEngine.Merge(local, remote);
        Assert.AreEqual(before, SyncProtocol.Serialize(local));
        SyncProtocol.Apply(local, merge.MergedState);
        var edited = local.Papers[0].KnowledgeNodes.Single(n => n.Id == "child");
        Assert.AreSame(original, edited);
        Assert.AreEqual("parent", edited.ParentId);
        Assert.AreEqual("edited", edited.Title);
        Assert.AreEqual("kept", edited.Summary);
        Assert.AreEqual(2048L, edited.Order);
        Assert.AreEqual(2, edited.ExtraFields!["futureField"].GetProperty("nested").GetArrayLength());
    }

    [TestMethod]
    public void ConcurrentTextConvergesAndLaterResolutionDominatesBranches()
    {
        var left = ParseNodes("""[{"id":"n","title":"甲","content":"原文甲","textVersion":{"a":2}}]""");
        var right = ParseNodes("""[{"id":"n","title":"乙","content":"原文乙","textVersion":{"a":1,"b":1}}]""");
        var joined = DataMergeEngine.Merge(left, right).MergedState;
        Assert.IsTrue(JsonNode.DeepEquals(SyncProtocol.Document(joined), SyncProtocol.Document(DataMergeEngine.Merge(right, left).MergedState)));
        Assert.IsTrue(JsonNode.DeepEquals(SyncProtocol.Document(joined), SyncProtocol.Document(DataMergeEngine.Merge(joined, left).MergedState)));
        var paper = joined.Papers.Single();
        CollectionAssert.AreEquivalent(new[] { "原文甲", "原文乙" },
            paper.KnowledgeConflicts.Select(conflict => conflict.Candidate.Content).ToArray());
        var tracker = new SyncChangeTracker();
        tracker.Capture(joined);
        paper.KnowledgeConflicts.Clear();
        Assert.IsTrue(tracker.Update(joined));
        Assert.AreEqual(0, DataMergeEngine.Merge(joined, right).MergedState.Papers.Single().KnowledgeConflicts.Count);
    }

    [TestMethod]
    public void ConcurrentMovesSelectManualAndExposeOnlyOneTemporaryCycleBreak()
    {
        var left = ParseNodes("""
            [{"id":"a","parentId":"b","placement":"manual","moveVersion":{"a":2}},
            {"id":"b","parentId":null,"placement":"manual","moveVersion":{"a":1}}]
            """);
        var right = ParseNodes("""
            [{"id":"a","parentId":"z","placement":"auto","moveVersion":{"a":1,"b":1}},
            {"id":"b","parentId":"a","placement":"manual","moveVersion":{"a":1,"b":1}}]
            """);
        var merged = DataMergeEngine.Merge(left, right).MergedState.Papers.Single();
        Assert.AreEqual("b", merged.KnowledgeNodes.Single(n => n.Id == "a").ParentId);
        Assert.AreEqual("a", merged.KnowledgeNodes.Single(n => n.Id == "b").ParentId);
        CollectionAssert.AreEquivalent(new[] { "b" }, KnowledgeSync.PendingInView(merged).ToArray());
        Assert.IsTrue(merged.KnowledgeConflicts.Any(c => c.Kind == "move" && c.Candidate.ParentId == "z"));
    }

    [TestMethod]
    public void ConcurrentTextSurvivesPermanentDeleteAndOfflineChildStaysVisible()
    {
        var local = ParseNodes("""[{"id":"parent","content":"seen","textVersion":{"a":1}}]""");
        var tracker = new SyncChangeTracker();
        tracker.Capture(local);
        local.Papers.Single().KnowledgeNodes.Clear();
        Assert.IsTrue(tracker.Update(local));
        var remote = ParseNodes("""
            [{"id":"parent","content":"offline","textVersion":{"a":1,"b":1}},
            {"id":"child","parentId":"parent","placement":"manual","textVersion":{"b":1}}]
            """);
        var merged = DataMergeEngine.Merge(local, remote).MergedState;
        Assert.AreEqual("offline", merged.SyncTombstones.Single().RecoveryNodes.Single().Content);
        Assert.AreEqual("child", merged.Papers.Single().KnowledgeNodes.Single().Id);
        CollectionAssert.AreEquivalent(new[] { "child" }, KnowledgeSync.PendingInView(merged.Papers.Single()).ToArray());
        Assert.AreEqual("parent", merged.Papers.Single().KnowledgeNodes.Single().ParentId);
        var again = DataMergeEngine.Merge(remote, merged).MergedState;
        Assert.IsTrue(JsonNode.DeepEquals(SyncProtocol.Document(merged), SyncProtocol.Document(again)));
    }

    [TestMethod]
    public void StandardAndKnowledgeDocumentsContainOnlyTheirOwnData()
    {
        var state = ParseNodes("""[{"id":"n","title":"资料"}]""");
        state.Papers.Add(new() { Id = "todo" });
        state.SyncTombstones.Add(new() { Type = "knowledgeNode", ParentPaperId = "knowledge", Id = "deleted" });
        state.SyncTombstones.Add(new() { Type = "item", ParentPaperId = "todo", Id = "old-item" });
        var standard = SyncProtocol.Serialize(state, SyncChannel.Standard);
        var knowledge = SyncProtocol.Serialize(state, SyncChannel.Knowledge);
        Assert.AreEqual("todo", SyncProtocol.Deserialize(standard, SyncChannel.Standard).Papers.Single().Id);
        Assert.AreEqual("deleted", SyncProtocol.Deserialize(knowledge, SyncChannel.Knowledge).SyncTombstones.Single().Id);
        Assert.IsFalse(standard.Contains("knowledge"));
        Assert.IsFalse(knowledge.Contains("old-item"));
        CollectionAssert.AreEquivalent(new[] { "schemaVersion", "papers", "syncTombstones" },
            SyncProtocol.Document(state, SyncChannel.Knowledge).Select(entry => entry.Key).ToArray());
    }

    [TestMethod]
    public async Task WindowsDocumentRoundTripsThroughDart()
    {
        var dart = Environment.GetEnvironmentVariable("PAPERTODO_DART");
        if (string.IsNullOrWhiteSpace(dart)) Assert.Inconclusive("Set PAPERTODO_DART to the Dart executable.");
        var root = new DirectoryInfo(AppContext.BaseDirectory);
        while (root != null && !File.Exists(Path.Combine(root.FullName, "tests", "sync_roundtrip.dart"))) root = root.Parent;
        Assert.IsNotNull(root);
        var temp = Directory.CreateTempSubdirectory("papertodo-roundtrip-");
        try
        {
            var source = Path.Combine(temp.FullName, "from-windows.json");
            var output = Path.Combine(temp.FullName, "from-dart.json");
            var state = ParseNodes("""
                [{"id":"parent","title":"父分支","placement":"manual"},{"id":"child","parentId":"parent","placement":"manual",
                "content":"原文 C# 和 JDK 1.8\n原样保留","textVersion":{"a":1},"custom":{"version":3}},
                {"id":"remove","parentId":"parent","textVersion":{"a":2}}]
                """);
            var title = "跨端同步" + new string('长', 100) + "📝";
            var size = new PaperDesktopSize(477, 523, 46);
            state.Papers.Add(new() { Id = "note", Type = "note", Title = title, DesktopSize = size });
            state.Papers.Add(new() { Id = "todo", Items = [new() { Id = "item" }] });
            await File.WriteAllTextAsync(source, SyncProtocol.Serialize(state));
            var start = new ProcessStartInfo(dart)
            {
                UseShellExecute = false, RedirectStandardError = true, WorkingDirectory = root.FullName,
                ArgumentList = { "--packages=mobile/.dart_tool/package_config.json", "tests/sync_roundtrip.dart", source, output }
            };
            using var process = Process.Start(start)!;
            var error = process.StandardError.ReadToEndAsync();
            await process.WaitForExitAsync();
            Assert.AreEqual(0, process.ExitCode, await error);
            var returned = SyncProtocol.Deserialize(await File.ReadAllTextAsync(output));
            var note = returned.Papers.Single(p => p.Id == "note");
            Assert.AreEqual(size, note.DesktopSize);
            Assert.AreEqual(title, note.Title);
            var merged = DataMergeEngine.Merge(state, returned).MergedState;
            var paper = merged.Papers.Single(p => p.Id == "knowledge");
            var child = paper.KnowledgeNodes.Single(n => n.Id == "child");
            Assert.AreEqual("原文 C# 和 JDK 1.8\n原样保留\n安卓补充", child.Content);
            Assert.AreEqual("parent", child.ParentId);
            Assert.AreEqual(3, child.ExtraFields!["custom"].GetProperty("version").GetInt32());
            Assert.AreEqual("remove", merged.SyncTombstones.Single().Id);
            Assert.AreEqual(2L, merged.SyncTombstones.Single().DeleteVersion["a"]);
            Assert.IsFalse(paper.KnowledgeNodes.Any(n => n.Id == "remove"));
        }
        finally { temp.Delete(recursive: true); }
    }
}
