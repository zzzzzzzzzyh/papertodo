using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace PaperTodo;

internal sealed partial class KnowledgeSearch
{
    internal sealed record Hit(string Id, string Title, string Path, string Excerpt, bool Exact, bool Literal, bool Semantic, double Score);
    private sealed record Document(KnowledgeNode Node, string Title, string Path, string NormalizedPath, string Body, HashSet<string> Terms);
    private readonly Dictionary<string, Document> _documents;
    private static readonly HashSet<string> GenericTitles = new(StringComparer.Ordinal)
    {
        "the", "and", "all", "note", "todo", "get", "set", "add", "put", "java", "api", "test", "testing",
        "code", "tools", "example", "examples", "overview", "python", "javascript", "database", "server", "client"
    };

    [GeneratedRegex(@"[\p{IsCJKUnifiedIdeographs}\p{IsCJKUnifiedIdeographsExtensionA}]+|[^\p{IsCJKUnifiedIdeographs}\p{IsCJKUnifiedIdeographsExtensionA}\s\p{P}\p{S}][\p{L}\p{N}_.+#-]*", RegexOptions.CultureInvariant)]
    private static partial Regex TokenPattern();
    [GeneratedRegex(@"\s+", RegexOptions.CultureInvariant)]
    private static partial Regex Spaces();
    [GeneratedRegex(@"[。！？!?;\r\n]", RegexOptions.CultureInvariant)]
    private static partial Regex SentenceEnd();

    public KnowledgeSearch(PaperData paper, KnowledgeTree tree)
    {
        _documents = tree.Nodes.Values.ToDictionary(node => node.Id, node =>
        {
            var title = Normalize(node.DisplayText);
            var body = Normalize(node.Text);
            var path = string.Join(" › ", tree.Ancestors(node).Reverse().Select(parent => parent.DisplayText)
                .Prepend(paper.Title));
            var normalizedPath = Normalize(path);
            var terms = Terms($"{title} {normalizedPath} {body}").ToHashSet(StringComparer.Ordinal);
            var captured = new KnowledgeNode { Id = node.Id, Title = node.Title, Content = node.Content, Summary = node.Summary };
            return new Document(captured, title, path, normalizedPath, body, terms);
        }, StringComparer.Ordinal);
    }

    public static string Normalize(string text) => Spaces().Replace(text.Normalize(NormalizationForm.FormKC).ToLowerInvariant(), " ").Trim();

    private static IEnumerable<string> Terms(string normalized)
    {
        foreach (Match match in TokenPattern().Matches(normalized))
        {
            var word = match.Value.TrimEnd('.', '-', '_');
            if (word.Length == 0) continue;
            // A Latin token adjacent to Han may have captured the first Han run.
            for (var i = 0; i < word.Length;)
            {
                var han = IsHan(word[i]);
                var start = i++;
                while (i < word.Length && IsHan(word[i]) == han) i++;
                if (!han || i - start == 1) yield return word[start..i];
                else
                    for (var j = start; j < i - 1; j++) yield return word.Substring(j, 2);
            }
        }
    }

    private static bool IsHan(char ch) => ch is >= '\u3400' and <= '\u9fff';

    public static string DisplayTitle(string content)
    {
        var collapsed = Spaces().Replace(content.Trim(), " ");
        var end = SentenceEnd().Match(content.Trim());
        if (end.Success && end.Index > 0) collapsed = Spaces().Replace(content.Trim()[..end.Index], " ");
        var starts = StringInfo.ParseCombiningCharacters(collapsed);
        return starts.Length <= 72 ? collapsed : collapsed[..starts[72]].TrimEnd();
    }

    public IReadOnlyList<Hit> Literal(string query)
    {
        var needle = Normalize(query);
        if (needle.Length == 0) return [];
        var terms = Terms(needle).Distinct(StringComparer.Ordinal).ToArray();
        return _documents.Values.Select(doc =>
        {
            var exact = doc.Title == needle;
            double score = exact ? 200 : 0;
            score += ContainsPhrase(doc.Title, needle) ? 70 : 0;
            score += ContainsPhrase(doc.NormalizedPath, needle) ? 35 : 0;
            score += ContainsPhrase(doc.Body, needle) ? 16 : 0;
            if (terms.Length != 0)
                score += 10.0 * terms.Count(doc.Terms.Contains) / terms.Length;
            return new Hit(doc.Node.Id, doc.Node.DisplayText, doc.Path, Excerpt(doc.Node, needle), exact, true, false, score);
        }).Where(hit => hit.Score > 0)
            .OrderByDescending(hit => hit.Exact).ThenByDescending(hit => hit.Score)
            .ThenBy(hit => hit.Id, StringComparer.Ordinal).Take(30).ToList();
    }

    public IReadOnlyList<Hit> Fuse(string query, IReadOnlyList<Hit> literal,
        IReadOnlyList<(string Id, string Excerpt)> semantic)
    {
        var hits = new Dictionary<string, Hit>(StringComparer.Ordinal);
        for (var i = 0; i < literal.Count; i++) hits.Add(literal[i].Id, literal[i] with { Score = 1.0 / (61 + i) });
        for (var i = 0; i < semantic.Count && i < 30; i++)
        {
            var (id, excerpt) = semantic[i];
            if (!_documents.TryGetValue(id, out var doc)) continue;
            if (hits.TryGetValue(id, out var both))
                hits[id] = both with { Semantic = true, Score = both.Score + 1.0 / (61 + i) };
            else
                hits[id] = new Hit(id, doc.Node.DisplayText, doc.Path, excerpt, doc.Title == Normalize(query), false, true, 1.0 / (61 + i));
        }
        return hits.Values.OrderByDescending(hit => hit.Exact).ThenByDescending(hit => hit.Score)
            .ThenBy(hit => hit.Id, StringComparer.Ordinal).Take(30).ToList();
    }

    public KnowledgeNode? Duplicate(string content)
    {
        var normalized = Normalize(content);
        return _documents.Values.Where(doc => doc.Body.Length > 0 && doc.Body == normalized)
            .OrderBy(doc => doc.Node.Id, StringComparer.Ordinal).Select(doc => doc.Node).FirstOrDefault();
    }

    public IReadOnlyList<Hit> Candidates(string source, string? sourceId, KnowledgeTree tree, int limit = 3) =>
        Literal(source).Where(hit => hit.Id != sourceId && !tree.InPendingGroup(_documents[hit.Id].Node))
            .OrderByDescending(hit => IsExactInSource(source, tree.Nodes[hit.Id]))
            .Take(limit).ToList();

    public static bool IsExactInSource(string content, KnowledgeNode node)
    {
        var title = Normalize(node.DisplayText);
        var words = Terms(title).ToArray();
        if ((title.Length < 3 && title != "c#") || title.Length > 72 || words.Length is 0 or > 6) return false;
        if (words.Length == 1 && GenericTitles.Contains(title)) return false;
        return ContainsPhrase(Normalize(content), title);
    }

    public static bool ContainsPhrase(string text, string term)
    {
        if (term.Length == 0) return false;
        if (term.Any(IsHan)) return text.Contains(term, StringComparison.Ordinal);
        for (var start = 0; start <= text.Length - term.Length;)
        {
            var at = text.IndexOf(term, start, StringComparison.Ordinal);
            if (at < 0) break;
            var end = at + term.Length;
            if ((at == 0 || !IsIdentifierPart(text[at - 1])) &&
                (end == text.Length || !IsIdentifierPart(text[end]) ||
                (text[end] == '.' && (end + 1 == text.Length || !IsIdentifierPart(text[end + 1])))))
                return true;
            start = at + 1;
        }
        return false;
    }

    private static bool IsIdentifierPart(char value) => !IsHan(value) && (char.IsLetterOrDigit(value) || value is '.' or '_' or '+' or '#');

    private static string Excerpt(KnowledgeNode node, string needle)
    {
        var original = node.Text;
        var text = Spaces().Replace(original, " ").Trim();
        var index = Math.Max(0, text.IndexOf(needle, StringComparison.OrdinalIgnoreCase) - 32);
        var end = Math.Min(text.Length, index + 116);
        return (index > 0 ? "…" : "") + text[index..end] + (end < text.Length ? "…" : "");
    }

    public IEnumerable<(string Id, string Title, string Path, string Body, string Summary)> Documents() =>
        _documents.Values.Select(doc => (doc.Node.Id, doc.Node.DisplayText, doc.Path, doc.Node.Text, ""));
}
