using System.Collections.Concurrent;
using System.IO;
using System.Numerics;
using System.Security.Cryptography;
using System.Text;
using Microsoft.ML.OnnxRuntime;

namespace PaperTodo;

internal sealed class KnowledgeEmbeddings
{
    private sealed record Segment(string Key, string Id, string Excerpt, int[] Tokens);
    private sealed class PaperIndex
    {
        public CancellationTokenSource? Work;
        public Segment[] Segments = [];
        public ConcurrentDictionary<string, float[]> Vectors = new(StringComparer.Ordinal);
        public int Indexed;
        public int Total;
    }

    private readonly string _directory;
    private readonly Func<bool> _enabled;
    private readonly ConcurrentDictionary<string, PaperIndex> _papers = new(StringComparer.Ordinal);
    private readonly SemaphoreSlim _network = new(1);
    private readonly SemaphoreSlim _inference = new(1);
    private readonly Timer _idle;
    private KnowledgeModel? _model;
    private int _queries;
    private volatile bool _failed;
    private volatile bool _maintenance;
    private string ModelDirectory => Path.Combine(_directory, "models");
    private string ActivePath => Path.Combine(ModelDirectory, "active");
    private string CacheDirectory => Path.Combine(_directory, "indices");

    public KnowledgeEmbeddings(string directory, Func<bool> enabled)
    {
        _directory = directory;
        _enabled = enabled;
        _idle = new Timer(_ => ReleaseWhenIdle(), null, Timeout.InfiniteTimeSpan, Timeout.InfiniteTimeSpan);
    }

    public bool Installed => CurrentModelDirectory() != null;
    public bool Failed => _failed;
    public bool Enabled => _enabled() && Installed && !_maintenance && !_failed;
    public (int Indexed, int Total) Progress(string id) => _papers.TryGetValue(id, out var index)
        ? (Volatile.Read(ref index.Indexed), Volatile.Read(ref index.Total)) : (0, 0);

    private string? CurrentModelDirectory()
    {
        try
        {
            var name = File.ReadAllText(ActivePath).Trim();
            if (!Guid.TryParseExact(name, "N", out _)) return null;
            var path = Path.Combine(ModelDirectory, name);
            return Directory.Exists(path) ? path : null;
        }
        catch (IOException) { return null; }
        catch (UnauthorizedAccessException) { return null; }
    }

    public async Task InstallAsync(IProgress<int> progress, CancellationToken token)
    {
        await _network.WaitAsync(token);
        try
        {
            var name = Guid.NewGuid().ToString("N");
            var directory = Path.Combine(ModelDirectory, name);
            try
            {
                await KnowledgeModel.DownloadAsync(directory, progress, token);
                await _inference.WaitAsync(token);
                try
                {
                    _maintenance = true;
                    StopJobs();
                    _model?.Dispose();
                    _model = null;
                    await Task.Run(() =>
                    {
                        using var trial = new KnowledgeModel(directory);
                        trial.Encode(trial.Tokenizer.Tokens("PaperTodo"));
                    }, token);
                    token.ThrowIfCancellationRequested();
                    var previous = CurrentModelDirectory();
                    File.WriteAllText(ActivePath + ".tmp", name);
                    File.Move(ActivePath + ".tmp", ActivePath, overwrite: true);
                    _failed = false;
                    if (previous != null && previous != directory) TryDeleteDirectory(previous);
                }
                finally { _maintenance = false; _inference.Release(); }
            }
            finally
            {
                if (!string.Equals(CurrentModelDirectory(), directory, StringComparison.Ordinal))
                    TryDeleteDirectory(directory);
            }
        }
        finally { _network.Release(); }
    }

    public async Task UninstallAsync()
    {
        await _network.WaitAsync();
        try
        {
            _maintenance = true;
            StopJobs();
            await _inference.WaitAsync();
            try
            {
                _model?.Dispose();
                _model = null;
                if (Directory.Exists(ModelDirectory)) Directory.Delete(ModelDirectory, recursive: true);
                if (Directory.Exists(CacheDirectory)) Directory.Delete(CacheDirectory, recursive: true);
                _papers.Clear();
                _failed = false;
            }
            finally { _inference.Release(); }
        }
        finally { _maintenance = false; _network.Release(); }
    }

    public void Stop()
    {
        StopJobs();
        _ = Task.Run(async () =>
        {
            await _inference.WaitAsync();
            try
            {
                if (!_enabled())
                {
                    _model?.Dispose();
                    _model = null;
                }
            }
            finally { _inference.Release(); }
        });
    }

    public void TryAgain() => _failed = false;

    private void StopJobs()
    {
        foreach (var paper in _papers.Values)
            lock (paper) paper.Work?.Cancel();
    }

    public void Remove(string id)
    {
        if (_papers.TryRemove(id, out var paper))
            lock (paper) paper.Work?.Cancel();
        try { File.Delete(CachePath(id)); }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }

    public void Prune(string id, IReadOnlyList<string> removed)
    {
        var dead = removed.ToHashSet(StringComparer.Ordinal);
        static string NodeOf(string key) => key.Length > 65 ? key[..^65] : "";
        var index = _papers.GetOrAdd(id, _ => new PaperIndex());
        lock (index)
        {
            index.Work?.Cancel();
            index.Segments = index.Segments.Where(segment => !dead.Contains(segment.Id)).ToArray();
            foreach (var key in index.Vectors.Keys)
                if (dead.Contains(NodeOf(key))) index.Vectors.TryRemove(key, out _);
        }
        _ = Task.Run(() =>
        {
            lock (index)
            {
                if (_maintenance || !_papers.TryGetValue(id, out var active) || !ReferenceEquals(active, index) || !File.Exists(CachePath(id))) return;
                var disk = ReadCache(id);
                foreach (var key in disk.Keys)
                    if (dead.Contains(NodeOf(key))) disk.TryRemove(key, out _);
                WriteCache(id, disk, cleanup: true);
            }
        });
    }

    public void Index(string id, KnowledgeSearch search)
    {
        if (!Enabled) return;
        var documents = search.Documents().ToArray();
        var paper = _papers.GetOrAdd(id, _ => new PaperIndex());
        lock (paper)
        {
            paper.Work?.Cancel();
            var work = new CancellationTokenSource();
            paper.Work = work;
            // Retain completed vectors by segment key. Hide previous hits until the new
            // segments are published and removed nodes have been filtered.
            paper.Segments = [];
            _ = Task.Run(() => IndexCoreAsync(id, paper, documents, work));
        }
    }

    private async Task IndexCoreAsync(string id, PaperIndex paper,
        (string Id, string Title, string Path, string Body, string Summary)[] documents, CancellationTokenSource work)
    {
        var token = work.Token;
        try
        {
            var source = CurrentModelDirectory() ?? throw new FileNotFoundException();
            var tokenizer = new KnowledgeTokenizer(File.ReadLines(Path.Combine(source, KnowledgeModel.VocabularyFile)));
            var segments = new List<Segment>();
            foreach (var document in documents)
            {
                token.ThrowIfCancellationRequested();
                foreach (var text in new[] { document.Title, document.Path, document.Body, document.Summary })
                {
                    var subdivisions = tokenizer.Segments(text).ToArray();
                    for (var i = 0; i < subdivisions.Length; i++)
                    {
                        var tokens = subdivisions[i];
                        var hash = SHA256.HashData(System.Runtime.InteropServices.MemoryMarshal.AsBytes(tokens.AsSpan()));
                        var key = document.Id + ":" + Convert.ToHexString(hash);
                        var position = i == 0 ? 0 : (int)((long)i * text.Length / subdivisions.Length);
                        if (position > 0 && char.IsLowSurrogate(text[position])) position--;
                        var end = Math.Min(text.Length, position + 150);
                        if (end < text.Length && char.IsLowSurrogate(text[end])) end--;
                        var excerpt = text[position..end].ReplaceLineEndings(" ");
                        segments.Add(new Segment(key, document.Id, excerpt, tokens));
                    }
                }
            }
            var unique = segments.DistinctBy(segment => segment.Key).ToArray();
            lock (paper)
            {
                token.ThrowIfCancellationRequested();
                if (paper.Vectors.IsEmpty) paper.Vectors = ReadCache(id);
                var desired = unique.Select(segment => segment.Key).ToHashSet(StringComparer.Ordinal);
                foreach (var key in paper.Vectors.Keys)
                    if (!desired.Contains(key)) paper.Vectors.TryRemove(key, out _);
                paper.Segments = unique;
                paper.Indexed = paper.Vectors.Count;
                paper.Total = unique.Length;
                WriteCache(id, paper.Vectors);
            }

            var pending = 0;
            foreach (var segment in unique)
            {
                token.ThrowIfCancellationRequested();
                if (paper.Vectors.ContainsKey(segment.Key)) continue;
                while (Volatile.Read(ref _queries) > 0)
                    await Task.Delay(15, token);
                var vector = await EncodeAsync(segment.Tokens, token);
                lock (paper)
                {
                    token.ThrowIfCancellationRequested();
                    paper.Vectors[segment.Key] = vector;
                    paper.Indexed++;
                    if (++pending % 64 == 0) WriteCache(id, paper.Vectors);
                }
            }
            lock (paper)
            {
                token.ThrowIfCancellationRequested();
                WriteCache(id, paper.Vectors);
            }
        }
        catch (OperationCanceledException) { }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or OnnxRuntimeException or InvalidDataException or ArgumentException or InvalidOperationException)
        {
            if (!token.IsCancellationRequested) _failed = true;
        }
        finally
        {
            lock (paper)
            {
                if (ReferenceEquals(paper.Work, work)) paper.Work = null;
                work.Dispose();
            }
        }
    }

    public async Task<IReadOnlyList<(string Id, string Excerpt)>> SearchAsync(string id, string query, CancellationToken token)
    {
        if (!Enabled || !_papers.TryGetValue(id, out var paper)) return [];
        Interlocked.Increment(ref _queries);
        try
        {
            var vector = await Task.Run(async () =>
            {
                await _inference.WaitAsync(token);
                try
                {
                    var model = GetModel();
                    return model.Encode(model.Tokenizer.Tokens(KnowledgeTokenizer.QueryPrefix + query));
                }
                finally { ScheduleIdle(); _inference.Release(); }
            }, token);
            return await Task.Run(() =>
            {
                var best = new Dictionary<string, (string Excerpt, float Score)>(StringComparer.Ordinal);
                foreach (var segment in paper.Segments)
                {
                    token.ThrowIfCancellationRequested();
                    if (!paper.Vectors.TryGetValue(segment.Key, out var values)) continue;
                    var score = Dot(vector, values);
                    if (!best.TryGetValue(segment.Id, out var previous) || previous.Score < score)
                        best[segment.Id] = (segment.Excerpt, score);
                }
                return best.OrderByDescending(pair => pair.Value.Score).ThenBy(pair => pair.Key, StringComparer.Ordinal)
                    .Take(30).Select(pair => (pair.Key, pair.Value.Excerpt)).ToArray();
            }, token);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or OnnxRuntimeException or InvalidDataException or ArgumentException or InvalidOperationException)
        {
            if (!token.IsCancellationRequested) _failed = true;
            return [];
        }
        finally { Interlocked.Decrement(ref _queries); }
    }

    private async Task<float[]> EncodeAsync(int[] ids, CancellationToken token)
    {
        await _inference.WaitAsync(token);
        try
        {
            token.ThrowIfCancellationRequested();
            return GetModel().Encode(ids);
        }
        finally { ScheduleIdle(); _inference.Release(); }
    }

    private KnowledgeModel GetModel()
    {
        if (!_enabled() || _maintenance) throw new OperationCanceledException();
        return _model ??= new KnowledgeModel(CurrentModelDirectory() ?? throw new FileNotFoundException());
    }

    private static float Dot(float[] left, float[] right)
    {
        var sum = Vector<float>.Zero;
        var i = 0;
        for (; i <= left.Length - Vector<float>.Count; i += Vector<float>.Count)
            sum += new Vector<float>(left, i) * new Vector<float>(right, i);
        var total = Vector.Sum(sum);
        for (; i < left.Length; i++) total += left[i] * right[i];
        return total;
    }

    private void ScheduleIdle() => _idle.Change(TimeSpan.FromSeconds(90), Timeout.InfiniteTimeSpan);

    private void ReleaseWhenIdle()
    {
        if (!_inference.Wait(0)) { ScheduleIdle(); return; }
        try
        {
            _model?.Dispose();
            _model = null;
        }
        finally { _inference.Release(); }
    }

    private string CachePath(string id) => Path.Combine(CacheDirectory,
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(id))) + ".bin");

    private ConcurrentDictionary<string, float[]> ReadCache(string id)
    {
        try
        {
            using var reader = new BinaryReader(File.OpenRead(CachePath(id)));
            if (reader.ReadString() != KnowledgeModel.IndexVersion) return new(StringComparer.Ordinal);
            var count = reader.ReadInt32();
            if (count < 0 || count > 250000) return new(StringComparer.Ordinal);
            var result = new ConcurrentDictionary<string, float[]>(StringComparer.Ordinal);
            for (var i = 0; i < count; i++)
            {
                var key = reader.ReadString();
                var vector = new float[KnowledgeModel.Dimensions];
                for (var j = 0; j < vector.Length; j++) vector[j] = reader.ReadSingle();
                if (vector.All(float.IsFinite)) result[key] = vector;
            }
            return result;
        }
        catch (IOException) { return new(StringComparer.Ordinal); }
        catch (UnauthorizedAccessException) { return new(StringComparer.Ordinal); }
        catch (FormatException) { return new(StringComparer.Ordinal); }
    }

    private void WriteCache(string id, ConcurrentDictionary<string, float[]> values, bool cleanup = false)
    {
        try
        {
            if ((!cleanup && !_enabled()) || _maintenance) return;
            Directory.CreateDirectory(CacheDirectory);
            var path = CachePath(id);
            using (var writer = new BinaryWriter(File.Create(path + ".tmp")))
            {
                writer.Write(KnowledgeModel.IndexVersion);
                writer.Write(values.Count);
                foreach (var (key, vector) in values)
                {
                    writer.Write(key);
                    foreach (var value in vector) writer.Write(value);
                }
            }
            File.Move(path + ".tmp", path, overwrite: true);
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }

    private static void TryDeleteDirectory(string directory)
    {
        try { if (Directory.Exists(directory)) Directory.Delete(directory, recursive: true); }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }
}
