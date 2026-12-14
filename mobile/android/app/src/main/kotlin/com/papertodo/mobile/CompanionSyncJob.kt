package com.papertodo.mobile

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor

class CompanionSyncJob : JobService() {
    private var engine: FlutterEngine? = null
    private var cleanup: (() -> Unit)? = null
    private var parameters: JobParameters? = null
    private val handler = Handler(Looper.getMainLooper())
    private val timeout = Runnable { finish(true) }

    override fun onStartJob(params: JobParameters): Boolean {
        if (CompanionBridge.foreground) {
            if (params.jobId != PERIODIC) CompanionBridge.notifyActions(params.jobId == REFRESH)
            return false
        }
        if (engine != null) {
            // A tap while a scheduled sync is running must not drop the queued action.
            handler.post { jobFinished(params, true) }
            return true
        }
        parameters = params
        val loader = FlutterInjector.instance().flutterLoader()
        loader.startInitialization(applicationContext)
        loader.ensureInitializationComplete(applicationContext, null)
        val backgroundEngine = FlutterEngine(applicationContext)
        engine = backgroundEngine
        cleanup = CompanionBridge.attach(applicationContext, backgroundEngine, widgetEdit = params.jobId == EDIT) { retry -> finish(retry) }
        handler.postDelayed(timeout, 120_000)
        backgroundEngine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "backgroundSync"))
        return true
    }
    private fun finish(retry: Boolean) {
        val params = parameters
        parameters = null
        handler.removeCallbacks(timeout)
        engine?.destroy(); engine = null
        cleanup?.invoke(); cleanup = null
        if (params != null) jobFinished(params, retry)
    }
    override fun onStopJob(params: JobParameters): Boolean {
        if (parameters?.jobId != params.jobId) return true
        parameters = null
        finish(false)
        return true
    }
    companion object {
        private const val PERIODIC = 27100
        private const val EDIT = 27101
        private const val REFRESH = 27102
        fun schedulePeriodic(context: Context) {
            val scheduler = context.getSystemService(JobScheduler::class.java)
            val cache = CompanionCache.state(context)
            if (!cache.optBoolean("syncEnabled")) { scheduler.cancel(PERIODIC); return }
            val interval = cache.optInt("syncBackgroundMinutes", 15)
                .coerceIn(15, 120) * 60_000L
            if (scheduler.getPendingJob(PERIODIC)?.intervalMillis == interval) return
            scheduler.schedule(JobInfo.Builder(PERIODIC, ComponentName(context, CompanionSyncJob::class.java))
                .setPeriodic(interval).setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY).setPersisted(true).build())
        }
        fun scheduleNow(context: Context, manualRefresh: Boolean) {
            if (CompanionBridge.foreground) {
                CompanionBridge.notifyActions(manualRefresh)
                return
            }
            // Always commit widget edits locally, including when cloud sync is disabled.
            val id = if (manualRefresh) REFRESH else EDIT
            val result = context.getSystemService(JobScheduler::class.java).schedule(
                JobInfo.Builder(id, ComponentName(context, CompanionSyncJob::class.java))
                    .setOverrideDeadline(0).build())
            if (result != JobScheduler.RESULT_SUCCESS && manualRefresh) {
                android.widget.Toast.makeText(context, R.string.widget_retry, android.widget.Toast.LENGTH_SHORT).show()
            }
        }
    }
}
