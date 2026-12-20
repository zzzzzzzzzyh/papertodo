using System.Globalization;

namespace PaperTodo;

public static class PaperTitles
{
    // This setting only controls the capsule preview.
    public const int DefaultMaxTitleLength = 6;
    public const int MinConfigurableTitleLength = 2;
    public const int MaxConfigurableTitleLength = 20;

    public static int NormalizeMaxTitleLength(int value)
    {
        if (value <= 0)
        {
            return DefaultMaxTitleLength;
        }

        return Math.Clamp(value, MinConfigurableTitleLength, MaxConfigurableTitleLength);
    }

    public static string DefaultTitle(string paperType, int number)
    {
        return DefaultPrefix(paperType) + Math.Max(1, number).ToString(CultureInfo.InvariantCulture);
    }

    public static string DefaultPrefix(string paperType) => paperType switch
    {
        PaperTypes.Knowledge => Strings.Get("KnowledgeTitlePrefix"),
        PaperTypes.Note => "笔记",
        _ => "待办"
    };

    public static string CleanCustomTitle(string? title)
    {
        return string.Concat((title ?? "").Where(ch => !char.IsControl(ch))).Trim();
    }

    public static string EffectiveTitle(PaperData paper, int fallbackNumber)
    {
        var title = CleanCustomTitle(paper.Title);
        return string.IsNullOrWhiteSpace(title)
            ? DefaultTitle(paper.Type, fallbackNumber)
            : title;
    }

    public static string CapsuleText(string text, int maxLength)
    {
        var indexes = StringInfo.ParseCombiningCharacters(text);
        if (indexes.Length <= maxLength)
        {
            return text;
        }

        return text[..indexes[maxLength]] + "…";
    }
}
