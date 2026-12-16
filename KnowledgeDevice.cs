using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Runtime.InteropServices;

namespace PaperTodo;

internal sealed class KnowledgeDevice
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);
    private string ConfigPath => Path.Combine(DirectoryPath, "settings.json");
    public string DirectoryPath { get; }
    public KnowledgePreferences Preferences { get; private set; } = new();
    public KnowledgeEmbeddings Embeddings { get; }

    public KnowledgeDevice(string statePath)
    {
        DirectoryPath = DirectoryFor(statePath);
        try
        {
            if (File.Exists(ConfigPath))
                Preferences = JsonSerializer.Deserialize<KnowledgePreferences>(File.ReadAllText(ConfigPath), Json) ?? new();
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
        catch (JsonException) { }
        Embeddings = new KnowledgeEmbeddings(DirectoryPath, () => Preferences.Semantic);
    }

    public static string InstallationActor(string statePath, string fallback)
    {
        var directory = DirectoryFor(statePath);
        var path = Path.Combine(directory, "installation-id");
        try
        {
            if (File.Exists(path) && Guid.TryParse(File.ReadAllText(path).Trim(), out var existing)) return existing.ToString();
            Directory.CreateDirectory(directory);
            var id = Guid.NewGuid().ToString();
            var temporary = path + ".tmp";
            File.WriteAllText(temporary, id);
            File.Move(temporary, path, overwrite: true);
            return id;
        }
        catch (IOException) { return fallback; }
        catch (UnauthorizedAccessException) { return fallback; }
    }

    private static string DirectoryFor(string statePath)
    {
        var key = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(Path.GetFullPath(statePath).ToUpperInvariant())))[..16];
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PaperTodo", "Knowledge", key);
    }

    public KnowledgeViewState View(string id)
    {
        if (!Preferences.Views.TryGetValue(id, out var view)) Preferences.Views.Add(id, view = new KnowledgeViewState());
        return view;
    }

    public bool Save(KnowledgePreferences? value = null)
    {
        try
        {
            Directory.CreateDirectory(DirectoryPath);
            var temporary = ConfigPath + ".tmp";
            File.WriteAllText(temporary, JsonSerializer.Serialize(value ?? Preferences, Json));
            File.Move(temporary, ConfigPath, overwrite: true);
            var semanticChanged = Preferences.Semantic != (value ?? Preferences).Semantic;
            if (value != null) Preferences = value;
            if (semanticChanged && !Preferences.Semantic) Embeddings.Stop();
            return true;
        }
        catch (IOException) { return false; }
        catch (UnauthorizedAccessException) { return false; }
    }
}

internal sealed class KnowledgePreferences
{
    public bool Literal { get; set; } = true;
    public bool Semantic { get; set; }
    public bool AutomaticPlacement { get; set; }
    public bool AiEnabled { get; set; }
    public string Provider { get; set; } = "openai";
    public string Endpoint { get; set; } = "";
    public string Model { get; set; } = "";
    public string ProtectedKey { get; set; } = "";
    public bool ConnectionVerified { get; set; }
    public Dictionary<string, KnowledgeViewState> Views { get; set; } = new(StringComparer.Ordinal);
}

internal sealed class KnowledgeViewState
{
    public string Mode { get; set; } = "tree";
    public string? Selected { get; set; }
    public string? Focus { get; set; }
    public HashSet<string> Collapsed { get; set; } = new(StringComparer.Ordinal);
    public HashSet<string> MapCollapsed { get; set; } = new(StringComparer.Ordinal);
    public double TreeScroll { get; set; }
    public double MapScale { get; set; } = 1;
    public double MapX { get; set; }
    public double MapY { get; set; }
}

internal static class KnowledgeCredentials
{
    [StructLayout(LayoutKind.Sequential)]
    private struct Blob
    {
        public int Length;
        public IntPtr Data;
    }

    [DllImport("crypt32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CryptProtectData(in Blob input, IntPtr description, IntPtr entropy, IntPtr reserved,
        IntPtr prompt, uint flags, out Blob output);

    [DllImport("crypt32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CryptUnprotectData(in Blob input, IntPtr description, IntPtr entropy, IntPtr reserved,
        IntPtr prompt, uint flags, out Blob output);

    [DllImport("kernel32.dll")]
    private static extern IntPtr LocalFree(IntPtr value);

    public static string Protect(string value) => value.Length == 0 ? "" : Convert.ToBase64String(Transform(Encoding.UTF8.GetBytes(value), encrypt: true));
    public static string Unprotect(string value)
    {
        if (value.Length == 0) return "";
        var bytes = Transform(Convert.FromBase64String(value), encrypt: false);
        try { return Encoding.UTF8.GetString(bytes); }
        finally { CryptographicOperations.ZeroMemory(bytes); }
    }

    private static byte[] Transform(byte[] bytes, bool encrypt)
    {
        var input = new Blob { Length = bytes.Length, Data = Marshal.AllocHGlobal(bytes.Length) };
        try
        {
            Marshal.Copy(bytes, 0, input.Data, bytes.Length);
            var accepted = encrypt
                ? CryptProtectData(in input, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, 1, out var output)
                : CryptUnprotectData(in input, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, 1, out output);
            if (!accepted) throw new CryptographicException(Marshal.GetLastPInvokeError());
            try
            {
                var result = new byte[output.Length];
                Marshal.Copy(output.Data, result, 0, result.Length);
                return result;
            }
            finally
            {
                for (var i = 0; i < output.Length; i++) Marshal.WriteByte(output.Data, i, 0);
                LocalFree(output.Data);
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(bytes);
            Marshal.Copy(bytes, 0, input.Data, bytes.Length);
            Marshal.FreeHGlobal(input.Data);
        }
    }
}
