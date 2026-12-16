using System.Globalization;
using System.IO;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text;
using Microsoft.ML.OnnxRuntime;
using Microsoft.ML.OnnxRuntime.Tensors;

namespace PaperTodo;

internal sealed class KnowledgeTokenizer
{
    private readonly Dictionary<string, int> _vocabulary;
    public const int ContentLimit = 510;
    public const int Overlap = 32;
    public const string QueryPrefix = "为这个句子生成表示以用于检索相关文章：";

    public KnowledgeTokenizer(IEnumerable<string> vocabulary)
    {
        _vocabulary = vocabulary.Select((token, index) => (token, index))
            .ToDictionary(pair => pair.token, pair => pair.index, StringComparer.Ordinal);
    }

    public int[] Tokens(string input)
    {
        var words = new List<string>();
        var word = new StringBuilder();
        void Flush()
        {
            if (word.Length > 0) { words.Add(word.ToString()); word.Clear(); }
        }

        foreach (var rune in input.Normalize(NormalizationForm.FormKC).ToLowerInvariant().EnumerateRunes())
        {
            if (Rune.IsWhiteSpace(rune)) { Flush(); continue; }
            var category = Rune.GetUnicodeCategory(rune);
            if (category is UnicodeCategory.Control or UnicodeCategory.Format || rune.Value == 0xfffd) continue;
            if (IsCjk(rune.Value) || IsPunctuation(rune.Value, category))
            {
                Flush();
                words.Add(rune.ToString());
            }
            else word.Append(rune.ToString());
        }
        Flush();

        var ids = new List<int>();
        foreach (var token in words)
        {
            var starts = StringInfo.ParseCombiningCharacters(token);
            if (starts.Length > 100)
            {
                ids.Add(_vocabulary["[UNK]"]);
                continue;
            }
            var offset = 0;
            var pieces = new List<int>();
            while (offset < token.Length)
            {
                var startIndex = Array.BinarySearch(starts, offset);
                var found = false;
                for (var i = starts.Length; i > startIndex; i--)
                {
                    var end = i == starts.Length ? token.Length : starts[i];
                    var candidate = (offset == 0 ? "" : "##") + token[offset..end];
                    if (!_vocabulary.TryGetValue(candidate, out var id)) continue;
                    pieces.Add(id);
                    offset = end;
                    found = true;
                    break;
                }
                if (!found)
                {
                    pieces.Clear();
                    pieces.Add(_vocabulary["[UNK]"]);
                    break;
                }
            }
            ids.AddRange(pieces);
        }
        return ids.ToArray();
    }

    private static bool IsCjk(int c) => c is >= 0x4e00 and <= 0x9fff or >= 0x3400 and <= 0x4dbf or
        >= 0x20000 and <= 0x2a6df or >= 0x2a700 and <= 0x2b73f or >= 0x2b740 and <= 0x2b81f or
        >= 0x2b820 and <= 0x2ceaf or >= 0xf900 and <= 0xfaff or >= 0x2f800 and <= 0x2fa1f;
    private static bool IsPunctuation(int value, UnicodeCategory category) =>
        value is >= 33 and <= 47 or >= 58 and <= 64 or >= 91 and <= 96 or >= 123 and <= 126 ||
        category is UnicodeCategory.ConnectorPunctuation or UnicodeCategory.DashPunctuation or
            UnicodeCategory.OpenPunctuation or UnicodeCategory.ClosePunctuation or UnicodeCategory.InitialQuotePunctuation or
            UnicodeCategory.FinalQuotePunctuation or UnicodeCategory.OtherPunctuation;

    public IEnumerable<int[]> Segments(string text)
    {
        var ids = Tokens(text);
        for (var start = 0; start < ids.Length; start += ContentLimit - Overlap)
        {
            var end = Math.Min(ids.Length, start + ContentLimit);
            yield return ids[start..end];
            if (end == ids.Length) break;
        }
    }

    public long[] Wrap(ReadOnlySpan<int> ids)
    {
        var length = Math.Min(ContentLimit, ids.Length);
        var result = new long[length + 2];
        result[0] = _vocabulary["[CLS]"];
        for (var i = 0; i < length; i++) result[i + 1] = ids[i];
        result[^1] = _vocabulary["[SEP]"];
        return result;
    }
}

internal sealed class KnowledgeModel : IDisposable
{
    public const string Revision = "75c43b069aac4d136ba6bc1122f995fedcfd2781";
    public const string IndexVersion = "bge-small-zh-int8-" + Revision + "-wordpiece-1";
    public const string ModelFile = "model_int8.onnx";
    public const string VocabularyFile = "vocab.txt";
    public const int Dimensions = 512;
    private static readonly HttpClient DownloadClient = new() { Timeout = TimeSpan.FromMinutes(15) };
    private static readonly (string Name, string Url, long Size, string Hash)[] Files =
    [
        (ModelFile, $"https://huggingface.co/Xenova/bge-small-zh-v1.5/resolve/{Revision}/onnx/{ModelFile}",
            23903394, "B9837C19CE154FF0726D398EE77ABBC03A7FAF0476C6F93016C84E531BE7EBB5"),
        (VocabularyFile, $"https://huggingface.co/Xenova/bge-small-zh-v1.5/raw/{Revision}/{VocabularyFile}",
            109540, "45BBAC6B341C319ADC98A532532882E91A9CEFC0329AA57BAC9AE761C27B291C")
    ];

    private readonly InferenceSession _session;
    public KnowledgeTokenizer Tokenizer { get; }

    public KnowledgeModel(string directory)
    {
        if (!Validate(directory)) throw new InvalidDataException(nameof(KnowledgeModel));
        Tokenizer = new KnowledgeTokenizer(File.ReadLines(Path.Combine(directory, VocabularyFile)));
        using var options = new SessionOptions
        {
            IntraOpNumThreads = Math.Clamp(Environment.ProcessorCount / 2, 1, 4),
            InterOpNumThreads = 1
        };
        _session = new InferenceSession(Path.Combine(directory, ModelFile), options);
    }

    public float[] Encode(ReadOnlySpan<int> ids)
    {
        var tokens = Tokenizer.Wrap(ids);
        var shape = new[] { 1, tokens.Length };
        var mask = new long[tokens.Length];
        Array.Fill(mask, 1L);
        using var output = _session.Run([
            NamedOnnxValue.CreateFromTensor("input_ids", new DenseTensor<long>(tokens, shape)),
            NamedOnnxValue.CreateFromTensor("attention_mask", new DenseTensor<long>(mask, shape)),
            NamedOnnxValue.CreateFromTensor("token_type_ids", new DenseTensor<long>(new long[tokens.Length], shape))
        ]);
        var hidden = output.Single(tensor => tensor.Name == "last_hidden_state").AsTensor<float>();
        if (hidden.Rank != 3 || hidden.Dimensions[2] != Dimensions)
            throw new InvalidDataException(nameof(KnowledgeModel));
        var vector = new float[Dimensions];
        double norm = 0;
        for (var i = 0; i < vector.Length; i++)
        {
            vector[i] = hidden[0, 0, i];
            norm += vector[i] * vector[i];
        }
        if (!double.IsFinite(norm) || norm == 0) throw new InvalidDataException(nameof(KnowledgeModel));
        for (var i = 0; i < vector.Length; i++) vector[i] /= (float)Math.Sqrt(norm);
        return vector;
    }

    public static bool Validate(string directory)
    {
        foreach (var file in Files)
        {
            var path = Path.Combine(directory, file.Name);
            if (!File.Exists(path) || new FileInfo(path).Length != file.Size) return false;
            using var stream = File.OpenRead(path);
            if (!Convert.ToHexString(SHA256.HashData(stream)).Equals(file.Hash, StringComparison.Ordinal)) return false;
        }
        return true;
    }

    public static async Task DownloadAsync(string directory, IProgress<int> progress, CancellationToken token)
    {
        var total = Files.Sum(file => file.Size);
        long completed = 0;
        Directory.CreateDirectory(directory);
        foreach (var file in Files)
        {
            using var response = await DownloadClient.GetAsync(file.Url, HttpCompletionOption.ResponseHeadersRead, token);
            response.EnsureSuccessStatusCode();
            await using var source = await response.Content.ReadAsStreamAsync(token);
            await using var target = File.Create(Path.Combine(directory, file.Name));
            var buffer = new byte[65536];
            long received = 0;
            while (true)
            {
                var count = await source.ReadAsync(buffer, token);
                if (count == 0) break;
                received += count;
                if (received > file.Size) throw new InvalidDataException(file.Name);
                await target.WriteAsync(buffer.AsMemory(0, count), token);
                progress.Report((int)((completed + received) * 100 / total));
            }
            completed += received;
        }
        token.ThrowIfCancellationRequested();
        if (!await Task.Run(() => Validate(directory), token)) throw new InvalidDataException(nameof(KnowledgeModel));
    }

    public void Dispose() => _session.Dispose();
}
