package com.papertodo.mobile

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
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
            if (params.jobId == REFRESH) {
                if (CompanionBridge.refreshWidget { feedback -> reportRefresh(params, feedback) }) return false
            } else {
                if (params.jobId == EDIT) CompanionBridge.notifyActions(false)
                return false
            }
        }
        if (engine != null) {
            // A tap while a scheduled sync is running must not drop the queued action.
            handler.post { jobFinished(params, true) }
            return true
        }
        parameters = params
        try {
            val loader = FlutterInjector.instance().flutterLoader()
            loader.startInitialization(applicationContext)
            loader.ensureInitializationComplete(applicationContext, null)
            val backgroundEngine = FlutterEngine(applicationContext)
            engine = backgroundEngine
            cleanup = CompanionBridge.attach(
                applicationContext, backgroundEngine, widgetEdit = params.jobId == EDIT,
                widgetRefresh = params.jobId == REFRESH,
                refreshCompleted = if (params.jobId == REFRESH) { feedback -> finish(false, feedback) } else null,
                completed = if (params.jobId != REFRESH) { retry -> finish(retry) } else null,
            )
            handler.postDelayed(timeout, 120_000)
            backgroundEngine.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "backgroundSync"))
        } catch (error: RuntimeException) {
            android.util.Log.e("CompanionSyncJob", "Cannot start background sync", error)
            handler.post { if (parameters === params) finish(true) }
        }
        return true
    }
    private fun reportRefresh(params: JobParameters, feedback: RefreshFeedback) {
        val request = params.extras.getString(REQUEST) ?: return
        PaperTodoWidget.finishRefresh(applicationContext, params.extras.getInt(WIDGET_ID), request, feedback)
    }

    private fun finish(retry: Boolean, feedback: RefreshFeedback = RefreshFeedback.FAILED) {
        val params = parameters
        parameters = null
        handler.removeCallbacks(timeout)
        engine?.destroy(); engine = null
        cleanup?.invoke(); cleanup = null
        if (params != null) {
            if (params.jobId == REFRESH) reportRefresh(params, feedback)
            jobFinished(params, retry && params.jobId != REFRESH)
        }
    }
    override fun onStopJob(params: JobParameters): Boolean {
        if (parameters?.jobId != params.jobId) return true
        if (params.jobId == REFRESH) reportRefresh(params, RefreshFeedback.FAILED)
        parameters = null
        finish(false)
        return params.jobId != REFRESH
    }
    companion object {
        private const val PERIODIC = 27100
        private const val EDIT = 27101
        private const val REFRESH = 27102
        private const val REQUEST = "widgetRefreshRequest"
        private const val WIDGET_ID = "widgetRefreshId"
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
        fun scheduleWidgetEdit(context: Context) {
            if (CompanionBridge.foreground) {
                CompanionBridge.notifyActions(false)
                return
            }
            // Always commit widget edits locally, including when cloud sync is disabled.
            context.getSystemService(JobScheduler::class.java).schedule(
                JobInfo.Builder(EDIT, ComponentName(context, CompanionSyncJob::class.java))
                    .setOverrideDeadline(0).build())
        }

        fun requestWidgetRefresh(context: Context, widgetId: Int, request: String) {
            val app = context.applicationContext
            fun complete(feedback: RefreshFeedback) = PaperTodoWidget.finishRefresh(app, widgetId, request, feedback)
            if (CompanionBridge.foreground && CompanionBridge.refreshWidget(::complete)) return
            val extras = PersistableBundle().apply {
                putInt(WIDGET_ID, widgetId)
                putString(REQUEST, request)
            }
            try {
                val result = app.getSystemService(JobScheduler::class.java).schedule(
                    JobInfo.Builder(REFRESH, ComponentName(app, CompanionSyncJob::class.java))
                        .setOverrideDeadline(0).setExtras(extras).build())
                if (result != JobScheduler.RESULT_SUCCESS) complete(RefreshFeedback.FAILED)
            } catch (_: RuntimeException) {
                complete(RefreshFeedback.FAILED)
            }
        }
    }
}
