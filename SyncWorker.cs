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
    private SyncSnapshot? _snapshot;
    private readonly CancellationTokenSource _lifetime = new();
    private CancellationTokenSource? _activeSync;

    public event Action<bool, string>? SyncStateChanged;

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
        _snapshot = null;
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
            return new SyncTestResult(false, "Sync already in progress");
        }

        try
        {
            SyncStateChanged?.Invoke(true, Strings.Get("SyncInProgress"));
            using var provider = SyncProviderFactory.Create(_controller.State);
            using var operation = CancellationTokenSource.CreateLinkedTokenSource(_lifetime.Token);
            _activeSync = operation;
            var token = operation.Token;

            provider.Revision.Cached = _snapshot;
            for (var attempt = 0; ; attempt++)
            {
                try { return await SyncOnceAsync(provider, token); }
                catch (SyncConflictException) when (attempt < 2) { provider.Revision.Cached = null; }
            }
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

    private async Task<SyncTestResult> SyncOnceAsync(ISyncStorageProvider provider, CancellationToken token)
    {
        // 1. Download remote data
        var remoteJson = await provider.DownloadDataJsonAsync(token);
        token.ThrowIfCancellationRequested();
        if (!_controller.State.SyncEnabled) return new SyncTestResult(false, "Sync is disabled");
        _controller.PrepareSyncState();

        var localState = _controller.State;
        // Only a validated, previously synced document can take the fast path.
        if (remoteJson != null && provider.Revision.NotModified
            && SyncProtocol.Serialize(localState) == remoteJson)
        {
            return CompleteSync(provider, remoteJson);
        }

        AppState? remoteState = null;
        if (remoteJson != null)
        {
            try
            {
                remoteState = SyncProtocol.Deserialize(remoteJson);
            }
            catch (Exception ex)
            {
                var msg = string.Format(Strings.Get("SyncFailed"), "Remote corrupted: " + ex.Message);
                _controller.State.LastSyncStatus = msg;
                SyncStateChanged?.Invoke(false, msg);
                return new SyncTestResult(false, msg);
            }
        }

        var needUpload = false;

        if (remoteState != null)
        {
            // 2. Merge local and remote
            var mergeResult = DataMergeEngine.Merge(localState, remoteState);

            if (mergeResult.HasChangesToLocal)
            {
                _controller.ApplySyncMergeResult(mergeResult.MergedState);
            }

            if (mergeResult.HasChangesToRemote || SyncProtocol.NeedsRewrite(remoteJson!))
            {
                needUpload = true;
            }
        }
        else
        {
            // Remote has no data yet -> upload local data
            needUpload = true;
        }

        if (needUpload)
        {
            var jsonToUpload = SyncProtocol.Serialize(_controller.State);
            remoteJson = jsonToUpload;
            if (!await provider.UploadDataJsonAsync(jsonToUpload, token))
                throw new InvalidOperationException("Remote storage did not confirm the upload.");
        }

        token.ThrowIfCancellationRequested();
        return CompleteSync(provider, remoteJson!);
    }

    private SyncTestResult CompleteSync(ISyncStorageProvider provider, string remoteJson)
    {
        _snapshot = provider.Revision.Snapshot(remoteJson);
        _controller.State.LastSyncTimeUtc = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        _controller.State.LastSyncStatus = Strings.Get("SyncSuccess");
        _controller.SaveNow(notifySync: false);

        SyncStateChanged?.Invoke(false, Strings.Get("SyncSuccess"));
        return new SyncTestResult(true, Strings.Get("SyncSuccess"));
    }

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
