using System;
using System.Net;
using System.Net.Http;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using PaperTodo;

namespace PaperTodo.Tests;

[TestClass]
public class SyncProviderTests
{
    private sealed class DavHandler(params int[] statuses) : HttpMessageHandler
    {
        public List<string> Calls { get; } = [];
        public string? Condition { get; private set; }

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            var status = statuses[Calls.Count];
            Calls.Add($"{request.Method} {request.RequestUri!.AbsolutePath}");
            Condition = request.Headers.IfNoneMatch.FirstOrDefault()?.ToString()
                ?? request.Headers.IfMatch.FirstOrDefault()?.ToString();
            var response = new HttpResponseMessage((HttpStatusCode)status);
            if (status == 200)
            {
                response.Content = new StringContent("remote");
                response.Headers.ETag = new("\"v1\"");
            }
            return Task.FromResult(response);
        }
    }

    [TestMethod]
    public async Task MissingDirectoryIsCreatedBeforeConditionalFirstWrite()
    {
        var dav = new DavHandler(409, 404, 201, 404, 201);
        using var provider = new WebDavSyncProvider("https://example.org/dav/", "", "", "", dav);
        Assert.IsNull(await provider.DownloadDataJsonAsync());
        Assert.IsTrue(await provider.UploadDataJsonAsync("{}"));
        CollectionAssert.AreEqual(new[] { "GET /dav/papertodo/data.json", "PROPFIND /dav/papertodo/",
            "MKCOL /dav/papertodo", "GET /dav/papertodo/data.json", "PUT /dav/papertodo/data.json" }, dav.Calls);
        Assert.AreEqual("*", dav.Condition);
    }

    [TestMethod]
    public async Task ExistingDirectoryConflictNeverBecomesAnEmptyRemote()
    {
        var dav = new DavHandler(409, 207, 409);
        using var provider = new WebDavSyncProvider("https://example.org/dav/", "", "", "", dav);
        await Assert.ThrowsExceptionAsync<HttpRequestException>(() => provider.DownloadDataJsonAsync());
        Assert.IsFalse(dav.Calls.Any(c => c.StartsWith("MKCOL")));
    }

    [TestMethod]
    public async Task RecheckReadsConcurrentFileAnd304RetainsWritePrecondition()
    {
        var dav = new DavHandler(409, 404, 405, 200, 304, 412);
        using var provider = new WebDavSyncProvider("https://example.org/dav/", "", "", "", dav);
        var remote = await provider.DownloadDataJsonAsync();
        Assert.AreEqual("remote", remote);
        provider.Revision.Cached = provider.Revision.Snapshot(remote!);
        Assert.AreEqual(remote, await provider.DownloadDataJsonAsync());
        Assert.AreEqual("\"v1\"", dav.Condition);
        await Assert.ThrowsExceptionAsync<SyncConflictException>(() => provider.UploadDataJsonAsync("{}"));
        Assert.AreEqual("\"v1\"", dav.Condition);
    }

    [TestMethod]
    public void IntervalDefaultsToFiveMinutesAndStaysLocal()
    {
        var state = new AppState();
        Assert.AreEqual(300, state.SyncIntervalSeconds);
        state.SyncIntervalSeconds = 120;
        Assert.IsFalse(SyncProtocol.Serialize(state).Contains("syncIntervalSeconds"));
    }

    [TestMethod]
    public void TestSyncProviderFactory_CreateWebDav()
    {
        var state = new AppState
        {
            SyncProvider = SyncProviders.WebDav,
            SyncWebDavUrl = "https://dav.jianguoyun.com/dav/",
            SyncWebDavUsername = "user@test.com",
            SyncWebDavPassword = "secret-app-password",
            SyncWebDavRemotePath = "/papertodo/data.json"
        };

        var provider = SyncProviderFactory.Create(state);
        Assert.IsInstanceOfType(provider, typeof(WebDavSyncProvider));
    }

    [TestMethod]
    public void TestSyncProviderFactory_CreateS3()
    {
        var state = new AppState
        {
            SyncProvider = SyncProviders.S3,
            SyncS3Endpoint = "https://s3.example.com",
            SyncS3Bucket = "my-bucket",
            SyncS3AccessKey = "AKIAEXAMPLE",
            SyncS3SecretKey = "secret123",
            SyncS3Region = "us-east-1"
        };

        var provider = SyncProviderFactory.Create(state);
        Assert.IsInstanceOfType(provider, typeof(S3SyncProvider));
    }

    [TestMethod]
    public void TestSyncProviderFactory_CreateCustom()
    {
        var state = new AppState
        {
            SyncProvider = SyncProviders.Custom,
            SyncCustomServerUrl = "https://sync.example.com",
            SyncCustomToken = "my-bearer-token"
        };

        var provider = SyncProviderFactory.Create(state);
        Assert.IsInstanceOfType(provider, typeof(CustomHttpSyncProvider));
    }

    [TestMethod]
    public async Task TestWebDav_EmptyUrlReturnsError()
    {
        var provider = new WebDavSyncProvider("", "", "", "");
        var res = await provider.TestConnectionAsync();
        Assert.IsFalse(res.Success);
    }

    [TestMethod]
    public async Task TestS3_EmptyEndpointReturnsError()
    {
        var provider = new S3SyncProvider("", "", "", "", "");
        var res = await provider.TestConnectionAsync();
        Assert.IsFalse(res.Success);
    }
}
