package com.papertodo.mobile

import android.app.Activity
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Paint
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.SizeF
import android.util.TypedValue
import android.view.View
import android.widget.RemoteViews
import android.widget.RemoteViewsService

class PaperTodoWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val choices = WidgetPaperPicker.choices(context)
        for (id in ids) updateWidget(context, manager, id, manager.getAppWidgetOptions(id), choices)
    }

    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle) {
        updateWidget(context, manager, id, options, WidgetPaperPicker.choices(context))
        manager.notifyAppWidgetViewDataChanged(id, R.id.widget_list)
    }

    private fun updateWidget(context: Context, manager: AppWidgetManager, id: Int, options: Bundle,
                             choices: Map<String, WidgetPaperPicker.Companion.Card>) {
        fun at(width: Float, height: Float) =
            buildViews(context, id, choices, WidgetTypography.forSize(width, height), height)
        @Suppress("DEPRECATION")
        val sizes = if (Build.VERSION.SDK_INT >= 31) options.getParcelableArrayList<SizeF>(AppWidgetManager.OPTION_APPWIDGET_SIZES)
            ?.filter { it.width > 0 && it.height > 0 }?.distinct()?.take(16).orEmpty() else emptyList()
        val views = if (Build.VERSION.SDK_INT >= 31 && sizes.isNotEmpty()) {
            RemoteViews(sizes.associateWith { at(it.width, it.height) })
        } else {
            val width = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH).takeIf { it > 0 } ?: 180
            val height = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT).takeIf { it > 0 } ?: 110
            val maxWidth = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, width).coerceAtLeast(width)
            val maxHeight = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, height).coerceAtLeast(height)
            RemoteViews(at(maxWidth.toFloat(), height.toFloat()), at(width.toFloat(), maxHeight.toFloat()))
        }
        manager.updateAppWidget(id, views)
    }

    private fun buildViews(context: Context, id: Int, choices: Map<String, WidgetPaperPicker.Companion.Card>,
                           size: WidgetTypography, heightDp: Float): RemoteViews {
        val small = size == WidgetTypography.MINI
        val views = RemoteViews(context.packageName,
            if (small) R.layout.paper_todo_widget_small else R.layout.paper_todo_widget)
        val style = WidgetPaperPicker.appearance(context, id)
        val colors = style.palette.resolve(context)
        views.setInt(R.id.widget_surface, "setColorFilter", colors.surface)
        views.setInt(R.id.widget_surface, "setImageAlpha", style.alpha)
        views.setTextColor(R.id.widget_title, colors.text)
        views.setTextColor(R.id.widget_preview, colors.text)
        views.setTextColor(R.id.widget_empty, colors.secondary)
        views.setTextColor(R.id.widget_refresh, colors.accent)
        views.setInt(R.id.widget_add, "setColorFilter", colors.accent)
        views.setInt(R.id.widget_choose, "setColorFilter", colors.accent)
        views.setTextViewTextSize(R.id.widget_title, TypedValue.COMPLEX_UNIT_SP, size.titleSp)
        views.setTextViewTextSize(R.id.widget_preview, TypedValue.COMPLEX_UNIT_SP, size.bodySp)
        views.setTextViewTextSize(R.id.widget_empty, TypedValue.COMPLEX_UNIT_SP, size.captionSp)
        if (small) {
            val fontScale = context.resources.configuration.fontScale
            val previewLines = ((heightDp - 46) / (size.bodySp * fontScale * 1.3f)).toInt().coerceAtLeast(1)
            views.setInt(R.id.widget_preview, "setMaxLines", previewLines)
        }
        val adapter = Intent(context, PaperTodoWidgetService::class.java)
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
            .putExtra(WIDGET_SIZE, size.name)
            .setData(Uri.parse("papertodo://widget/$id/${size.name}"))
        views.setRemoteAdapter(R.id.widget_list, adapter)
        views.setEmptyView(R.id.widget_list, R.id.widget_empty)
        val openIntent = Intent.makeMainActivity(ComponentName(context, MainActivity::class.java))
            .setFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra(MainActivity.OPEN_WIDGET_ID, id)
        val open = PendingIntent.getActivity(context, id, openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val picker = Intent(context, WidgetPaperPicker::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
        val choose = PendingIntent.getActivity(context, id, picker,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        views.setOnClickPendingIntent(R.id.widget_choose, choose)
        val selection = WidgetPaperPicker.selected(context, id)
        val card = selection?.let { choices[it] }
        views.setTextViewText(R.id.widget_title, when {
            card != null -> card.title
            selection != null -> context.getString(R.string.widget_missing)
            small -> context.getString(R.string.widget_todo)
            else -> "PaperTodo"
        })
        val preview = card?.preview
        val canAdd = preview == null && (selection == null || card != null)
        views.setViewVisibility(R.id.widget_add, if (canAdd) View.VISIBLE else View.GONE)
        if (canAdd) {
            val addIntent = Intent(openIntent).putExtra(MainActivity.ADD_WIDGET_TODO, true)
            val add = PendingIntent.getActivity(context, id.inv(), addIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            views.setOnClickPendingIntent(R.id.widget_add, add)
        }
        views.setViewVisibility(R.id.widget_tasks, if (preview == null) View.VISIBLE else View.GONE)
        views.setViewVisibility(R.id.widget_preview, if (preview == null) View.GONE else View.VISIBLE)
        views.setTextViewText(R.id.widget_preview, preview?.ifBlank { context.getString(R.string.widget_empty_note) })
        views.setOnClickPendingIntent(R.id.widget_preview, open)
        views.setTextViewText(R.id.widget_empty, when {
            selection == null -> context.getString(if (small) R.string.widget_empty_small else R.string.widget_empty)
            card == null -> context.getString(R.string.widget_missing_hint)
            else -> context.getString(R.string.widget_no_items)
        })
        showFeedback(context, views, refreshFeedback[id])
        views.setOnClickPendingIntent(R.id.widget_title, open)
        views.setOnClickPendingIntent(R.id.widget_empty, if (selection != null && card == null) choose else open)
        val refresh = PendingIntent.getBroadcast(context, id,
            Intent(context, PaperTodoWidget::class.java).setAction(REFRESH).putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        views.setOnClickPendingIntent(R.id.widget_refresh, refresh)
        val rowAction = PendingIntent.getActivity(context, id, Intent(context, WidgetRowAction::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION)
            .putExtra(MainActivity.OPEN_WIDGET_ID, id),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE)
        views.setPendingIntentTemplate(R.id.widget_list, rowAction)
        return views
    }

    override fun onDeleted(context: Context, ids: IntArray) {
        WidgetPaperPicker.clear(context, ids)
    }

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        if (intent.action == REFRESH) {
            val id = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
            if (id == AppWidgetManager.INVALID_APPWIDGET_ID || activeRefresh != null) return
            val request = java.util.UUID.randomUUID().toString()
            activeRefresh = request
            refreshRequests[id] = request
            refreshFeedback[id] = RefreshFeedback.RUNNING
            refresh(context, intArrayOf(id))
            CompanionSyncJob.requestWidgetRefresh(context, id, request)
            Handler(Looper.getMainLooper()).postDelayed({
                if (activeRefresh == request) finishRefresh(context, id, request, RefreshFeedback.FAILED)
            }, 120_000)
        }
    }
    companion object {
        private var activeRefresh: String? = null
        private val refreshRequests = mutableMapOf<Int, String>()
        private val refreshFeedback = mutableMapOf<Int, RefreshFeedback>()
        private fun showFeedback(context: Context, views: RemoteViews, feedback: RefreshFeedback?) {
            val busy = feedback == RefreshFeedback.RUNNING
            views.setViewVisibility(R.id.widget_refresh, if (busy) View.GONE else View.VISIBLE)
            views.setViewVisibility(R.id.widget_progress, if (busy) View.VISIBLE else View.GONE)
            views.setTextViewText(R.id.widget_refresh, feedback?.symbol ?: "↻")
            views.setContentDescription(R.id.widget_refresh, context.getString(feedback?.label ?: R.string.widget_refresh))
            if (feedback != null && !busy) views.setTextViewText(R.id.widget_title, context.getString(feedback.label))
        }
        internal fun finishRefresh(context: Context, id: Int, request: String, result: RefreshFeedback) {
            if (activeRefresh != null && activeRefresh != request) return
            if (id in refreshRequests &&
                (refreshRequests[id] != request || refreshFeedback[id] != RefreshFeedback.RUNNING)) return
            refreshRequests[id] = request
            activeRefresh = null
            refreshFeedback[id] = result
            refresh(context, intArrayOf(id))
            Handler(Looper.getMainLooper()).postDelayed({
                if (refreshRequests[id] == request && refreshFeedback[id] == result) {
                    refreshFeedback.remove(id)
                    refresh(context, intArrayOf(id))
                }
            }, 2600)
        }
        private const val REFRESH = "com.papertodo.mobile.WIDGET_REFRESH"
        fun refresh(context: Context, widgets: IntArray? = null) {
            val manager = AppWidgetManager.getInstance(context)
            val ids = widgets ?: manager.getAppWidgetIds(ComponentName(context, PaperTodoWidget::class.java))
            if (ids.isEmpty()) return
            PaperTodoWidget().onUpdate(context, manager, ids)
            manager.notifyAppWidgetViewDataChanged(ids, R.id.widget_list)
        }
    }
}

internal enum class RefreshFeedback(val symbol: String, val label: Int) {
    RUNNING("↻", R.string.widget_refresh_requested),
    LOCAL("✓", R.string.widget_refreshed),
    SYNCED("✓", R.string.widget_synced),
    SYNC_FAILED("!", R.string.widget_sync_failed),
    FAILED("!", R.string.widget_refresh_failed);

    companion object {
        fun fromResult(value: Any?) = when (value) {
            "local" -> LOCAL
            "synced" -> SYNCED
            "syncFailed" -> SYNC_FAILED
            else -> FAILED
        }
    }
}

class WidgetRowAction : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        try {
            val id = intent.getIntExtra(MainActivity.OPEN_WIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
            val paper = intent.getStringExtra("paperId") ?: return
            val item = intent.getStringExtra("itemId") ?: return
            if (id !in AppWidgetManager.getInstance(this)
                    .getAppWidgetIds(ComponentName(this, PaperTodoWidget::class.java))) return
            if (intent.hasExtra("done")) {
                CompanionCache.setDone(this, paper, item, intent.getBooleanExtra("done", true))
                PaperTodoWidget.refresh(this)
                CompanionNotifications.refresh(this)
                CompanionSyncJob.scheduleWidgetEdit(this)
            } else {
                startActivity(Intent.makeMainActivity(ComponentName(this, MainActivity::class.java))
                    .setFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                    .putExtra(MainActivity.OPEN_WIDGET_ID, id)
                    .putExtra(MainActivity.OPEN_WIDGET_PAPER, paper)
                    .putExtra(MainActivity.OPEN_WIDGET_ITEM, item))
            }
        } catch (error: Exception) {
            android.util.Log.e("PaperTodoWidget", "Widget action failed", error)
        } finally {
            finish()
        }
    }
}

private const val WIDGET_SIZE = "widgetTypography"

internal enum class WidgetTypography(
    val titleSp: Float, val bodySp: Float, val captionSp: Float, val rowPaddingDp: Int, val rowLines: Int
) {
    MINI(13f, 12f, 11f, 2, 2),
    COMPACT(14f, 13f, 10f, 4, 2),
    REGULAR(16f, 15f, 11f, 7, 3),
    LARGE(18f, 17f, 12f, 9, 4);

    companion object {
        fun forSize(width: Float, height: Float): WidgetTypography = when {
            width < 150 || height < 135 -> MINI
            width < 200 || height < 170 -> COMPACT
            width >= 235 && height >= 215 -> LARGE
            else -> REGULAR
        }
    }
}

class PaperTodoWidgetService : RemoteViewsService() {
    override fun onGetViewFactory(intent: Intent): RemoteViewsFactory = Factory(applicationContext,
        intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID),
        WidgetTypography.entries.firstOrNull { it.name == intent.getStringExtra(WIDGET_SIZE) } ?: WidgetTypography.REGULAR)
    internal class Factory(val context: Context, val widgetId: Int, private val size: WidgetTypography = WidgetTypography.REGULAR) : RemoteViewsFactory {
        data class Row(val paperId: String, val paperTitle: String, val id: String, val text: String, val done: Boolean)
        private var rows = listOf<Row>()
        private var palette = WidgetPalette.PAPER
        override fun onCreate() { onDataSetChanged() }
        override fun onDataSetChanged() {
            val next = mutableListOf<Row>()
            palette = WidgetPaperPicker.appearance(context, widgetId).palette.resolve(context)
            val selection = WidgetPaperPicker.selected(context, widgetId)
            val papers = CompanionCache.state(context).optJSONArray("papers")
            if (papers != null) for (p in 0 until papers.length()) {
                val paper = papers.getJSONObject(p)
                if (paper.optString("type") == "note" || (selection != null && paper.optString("id") != selection)) continue
                val items = paper.optJSONArray("items") ?: continue
                for (i in 0 until items.length()) {
                    val item = items.getJSONObject(i)
                    next.add(Row(paper.getString("id"), if (selection == null) paper.optString("title") else "", item.getString("id"),
                        item.optString("text"), item.optBoolean("done")))
                }
            }
            rows = next.sortedBy { it.done }
        }
        override fun getViewAt(position: Int): RemoteViews? {
            val row = rows.getOrNull(position) ?: return null
            val small = size == WidgetTypography.MINI
            return RemoteViews(context.packageName,
                if (small) R.layout.paper_todo_widget_row_small else R.layout.paper_todo_widget_row).apply {
                setViewVisibility(R.id.widget_row_title, if (small || row.paperTitle.isEmpty()) View.GONE else View.VISIBLE)
                setTextViewText(R.id.widget_row_title, row.paperTitle)
                setTextColor(R.id.widget_row_title, palette.secondary)
                setTextColor(R.id.widget_row_text, if (row.done) palette.secondary else palette.text)
                setTextColor(R.id.widget_row_check, palette.accent)
                setTextViewTextSize(R.id.widget_row_title, TypedValue.COMPLEX_UNIT_SP, size.captionSp)
                setTextViewTextSize(R.id.widget_row_text, TypedValue.COMPLEX_UNIT_SP, size.bodySp)
                setInt(R.id.widget_row_text, "setMaxLines", size.rowLines)
                val padding = (size.rowPaddingDp * context.resources.displayMetrics.density + 0.5f).toInt()
                setViewPadding(R.id.widget_row_content, 0, padding, 0, padding)
                setTextViewText(R.id.widget_row_text, row.text)
                setTextViewText(R.id.widget_row_check, if (row.done) "✓" else "○")
                setInt(R.id.widget_row_text, "setPaintFlags", Paint.ANTI_ALIAS_FLAG or if (row.done) Paint.STRIKE_THRU_TEXT_FLAG else 0)
                setContentDescription(R.id.widget_row_check, context.getString(if (row.done) R.string.widget_undo else R.string.widget_complete))
                val target = Intent().putExtra("paperId", row.paperId).putExtra("itemId", row.id)
                setOnClickFillInIntent(R.id.widget_row_check, Intent(target).putExtra("done", !row.done))
                setOnClickFillInIntent(R.id.widget_row_content, target)
            }
        }
        override fun getCount() = rows.size
        override fun getItemId(position: Int) = rows.getOrNull(position)?.id?.hashCode()?.toLong() ?: position.toLong()
        override fun getLoadingView(): RemoteViews? = null
        override fun getViewTypeCount() = 1
        override fun hasStableIds() = true
        override fun onDestroy() { rows = emptyList() }
    }
}
