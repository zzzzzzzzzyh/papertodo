using System.Net;
using System.Net.Http;

namespace PaperTodo;

public sealed class SyncConflictException : Exception
{
    public SyncConflictException() : base(Strings.Get("SyncConflictRetry")) { }
}

public sealed record SyncSnapshot(string ETag, string Json);

public sealed class SyncRevision
{
    private string? _etag;
    public bool NotModified { get; private set; }
    public bool Missing { get; private set; }
    public SyncSnapshot? Cached { get; set; }

    public void ApplyRead(HttpRequestMessage request)
    {
        if (Cached != null) request.Headers.IfNoneMatch.ParseAdd(Cached.ETag);
    }

    public SyncSnapshot? Snapshot(string json) => _etag == null ? null : new(_etag, json);

    public async Task<string?> ReadAsync(HttpResponseMessage response, CancellationToken token)
    {
        NotModified = response.StatusCode == HttpStatusCode.NotModified && Cached != null;
        if (NotModified && Cached != null)
        {
            Missing = false;
            _etag = Cached.ETag;
            return Cached.Json;
        }
        Observe(response);
        if (Missing) return null;
        response.EnsureSuccessStatusCode();
        return await response.Content.ReadAsStringAsync(token);
    }

    public void Observe(HttpResponseMessage response)
    {
        Missing = response.StatusCode == HttpStatusCode.NotFound;
        _etag = response.Headers.ETag is { IsWeak: false } tag ? tag.Tag : null;
    }
    public void Apply(HttpRequestMessage request)
    {
        if (Missing) request.Headers.TryAddWithoutValidation("If-None-Match", "*");
        else if (_etag != null) request.Headers.TryAddWithoutValidation("If-Match", _etag);
    }
    public static void Check(HttpResponseMessage response)
    {
        if (response.StatusCode == HttpStatusCode.PreconditionFailed) throw new SyncConflictException();
        response.EnsureSuccessStatusCode();
    }
}
