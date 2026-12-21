using System;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Threading;

namespace PaperTodo;

public sealed class SyncWorker : IDisposable
{
    private readonly AppController _controller;
    private readonly DispatcherTimer _debounceTimer;
    private readonly DispatcherTimer _periodicTimer;
    private readonly SemaphoreSlim _syncLock = new(1, 1);
    private bool _isDisposed;
    private readonly Dictionary<SyncChannel, SyncSnapshot?> _snapshots = new();
    private readonly CancellationTokenSource _lifetime = new();
    private CancellationTokenSource? _activeSync;

    public event Action<bool, string>? SyncStateChanged;
    internal bool IsSyncing => _activeSync != null;

    public SyncWorker(AppController controller)
    {
        _controller = controller;

        _debounceTimer = new DispatcherTimer
        {
            Interval = TimeSpan.FromSeconds(3)
        };
        _debounceTimer.Tick += async (_, _) =>
        {
            _debounceTimer.Stop();
            if (_controller.State.SyncOnChange) await PerformSyncAsync(isSilent: true);
        };

        _periodicTimer = new DispatcherTimer
        {
            Interval = TimeSpan.FromSeconds(controller.State.SyncIntervalSeconds)
        };
        _periodicTimer.Tick += async (_, _) =>
        {
            if (_controller.State.SyncEnabled)
            {
                await PerformSyncAsync(isSilent: true);
            }
        };

        if (_controller.State.SyncEnabled)
        {
            _periodicTimer.Start();
            if (!_controller.State.SyncOnOpen) return;
            Task.Delay(1500).ContinueWith(_ =>
            {
                if (!_isDisposed && _controller.State.SyncEnabled && _controller.State.SyncOnOpen)
                {
                    Application.Current?.Dispatcher?.InvokeAsync(async () =>
                    {
                        await PerformSyncAsync(isSilent: true);
                    });
                }
            });
        }
    }

    public void NotifyLocalDataChanged()
    {
        _debounceTimer.Stop();
        if (_isDisposed || !_controller.State.SyncEnabled || !_controller.State.SyncOnChange) return;
        _debounceTimer.Start();
    }

    public void CancelPendingEditSync() => _debounceTimer.Stop();

    public void OnSyncConfigChanged()
    {
        _activeSync?.Cancel();
        _snapshots.Clear();
        if (_controller.State.SyncEnabled)
        {
            RestartPeriodicTimer();
            NotifyLocalDataChanged();
        }
        else
        {
            _debounceTimer.Stop();
            _periodicTimer.Stop();
        }
    }

    public void RestartPeriodicTimer()
    {
        _periodicTimer.Stop();
        _periodicTimer.Interval = TimeSpan.FromSeconds(_controller.State.SyncIntervalSeconds);
        if (_controller.State.SyncEnabled) _periodicTimer.Start();
    }

    public async Task<SyncTestResult> PerformSyncAsync(bool isSilent)
    {
        if (_isDisposed || !_controller.State.SyncEnabled)
        {
            return new SyncTestResult(false, "Sync is disabled");
        }

        if (!await _syncLock.WaitAsync(0))
        {
            return new SyncTestResult(false, Strings.Get("SyncInProgress"));
        }

        try
        {
            using var operation = CancellationTokenSource.CreateLinkedTokenSource(_lifetime.Token);
            _activeSync = operation;
            SyncStateChanged?.Invoke(true, Strings.Get("SyncInProgress"));
            var token = operation.Token;

            var standard = await RunChannelAsync(SyncChannel.Standard, token);
            var knowledge = await RunChannelAsync(SyncChannel.Knowledge, token);
            var success = standard.Success && knowledge.Success &&
                (!knowledge.Unavailable || !HasKnowledge(_controller.State));
            var unavailableMessage = knowledge.Unavailable && HasKnowledge(_controller.State);
            var message = (standard.Success, knowledge.Success, knowledge.Unavailable) switch
            {
                (true, true, false) => Strings.Get("SyncSuccess"),
                (true, true, true) => Strings.Get(unavailableMessage ? "SyncKnowledgeUnavailable" : "SyncSuccess"),
                (true, false, _) => string.Format(Strings.Get("SyncOnlyStandardSucceeded"), knowledge.Error),
                (false, true, false) => string.Format(Strings.Get("SyncOnlyKnowledgeSucceeded"), standard.Error),
                _ => string.Format(Strings.Get("SyncFailed"), string.Join(" / ", new[] { standard.Error,
                    knowledge.Unavailable && !unavailableMessage ? null : knowledge.Error }
                    .Where(error => !string.IsNullOrEmpty(error))))
            };
            if (standard.Success || knowledge.Success && !knowledge.Unavailable)
                _controller.State.LastSyncTimeUtc = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
            _controller.State.LastSyncStatus = message;
            _controller.SaveNow(notifySync: false);
            SyncStateChanged?.Invoke(false, message);
            return new SyncTestResult(success, message);
        }
        catch (OperationCanceledException)
        {
            var message = Strings.Get("SyncCancelled");
            SyncStateChanged?.Invoke(false, message);
            return new SyncTestResult(false, message);
        }
        catch (Exception ex)
        {
            var msg = string.Format(Strings.Get("SyncFailed"), ex.Message);
            _controller.State.LastSyncStatus = msg;
            SyncStateChanged?.Invoke(false, msg);
            return new SyncTestResult(false, msg);
        }
        finally
        {
            _activeSync = null;
            _syncLock.Release();
        }
    }

    private async Task<(bool Success, bool Unavailable, string? Error)> RunChannelAsync(SyncChannel channel, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        try
        {
            using var provider = SyncProviderFactory.Create(_controller.State, channel);
            if (channel == SyncChannel.Knowledge && provider is CustomHttpSyncProvider custom &&
                !await custom.SupportsKnowledgeAsync(token))
            {
                _snapshots.Remove(channel);
                return (true, true, Strings.Get("SyncKnowledgeUnavailable"));
            }
            provider.Revision.Cached = _snapshots.GetValueOrDefault(channel);
            for (var attempt = 0; ; attempt++)
            {
                try
                {
                    var remoteJson = await SyncOnceAsync(provider, channel, token);
                    _snapshots[channel] = remoteJson == null ? null : provider.Revision.Snapshot(remoteJson);
                    return (true, false, null);
                }
                catch (SyncConflictException) when (attempt < 2) { provider.Revision.Cached = null; }
            }
        }
        catch (Exception ex) when (ex is not OperationCanceledException || !token.IsCancellationRequested)
        {
            _snapshots.Remove(channel);
            return (false, false, ex.Message);
        }
    }

    private async Task<string?> SyncOnceAsync(ISyncStorageProvider provider, SyncChannel channel, CancellationToken token)
    {
        var remoteJson = await provider.DownloadDataJsonAsync(token);
        token.ThrowIfCancellationRequested();
        _controller.PrepareSyncState();
        var localState = _controller.State;
        var localJson = SyncProtocol.Serialize(localState, channel);
        var hasUnsharedLayout = localState.Papers.Any(p =>
            (p.Type == PaperTypes.Knowledge) == (channel == SyncChannel.Knowledge) &&
            (p.DesktopVisibility == null || p.DesktopPosition == null || p.DesktopSize == null));
        if (!hasUnsharedLayout && remoteJson != null && provider.Revision.NotModified && localJson == remoteJson) return remoteJson;
        var needUpload = remoteJson == null;
        if (remoteJson == null && channel == SyncChannel.Knowledge && !HasKnowledge(localState))
        {
            return null;
        }
        if (remoteJson != null || hasUnsharedLayout)
        {
            var remoteState = remoteJson == null ? new AppState() : SyncProtocol.Deserialize(remoteJson, channel);
            var mergeResult = DataMergeEngine.Merge(localState, remoteState, channel, AppController.InitialDesktopPosition);
            if (mergeResult.HasChangesToLocal) _controller.ApplySyncMergeResult(mergeResult.MergedState);
            needUpload |= mergeResult.HasChangesToRemote || remoteJson != null && SyncProtocol.NeedsRewrite(remoteJson);
        }

        if (needUpload)
        {
            var jsonToUpload = SyncProtocol.Serialize(_controller.State, channel);
            remoteJson = jsonToUpload;
            if (!await provider.UploadDataJsonAsync(jsonToUpload, token))
                throw new InvalidOperationException("Remote storage did not confirm the upload.");
        }

        token.ThrowIfCancellationRequested();
        return remoteJson;
    }

    private static bool HasKnowledge(AppState state) =>
        state.Papers.Any(paper => paper.Type == PaperTypes.Knowledge) || state.SyncTombstones.Any(SyncProtocol.IsKnowledge);

    public void Dispose()
    {
        if (_isDisposed) return;
        _isDisposed = true;
        _lifetime.Cancel();
        _debounceTimer.Stop();
        _periodicTimer.Stop();
        // An in-flight continuation still owns the semaphore and releases it in finally.
    }
}
