package com.papertodo.mobile

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Paint
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.view.View
import android.widget.RemoteViews
import android.widget.RemoteViewsService

class PaperTodoWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val choices = WidgetPaperPicker.choices(context)
        for (id in ids) {
            val views = RemoteViews(context.packageName, R.layout.paper_todo_widget)
            val style = WidgetPaperPicker.appearance(context, id)
            val colors = style.palette.resolve(context)
            views.setInt(R.id.widget_surface, "setColorFilter", colors.surface)
            views.setInt(R.id.widget_surface, "setImageAlpha", style.alpha)
            views.setTextColor(R.id.widget_title, colors.text)
            views.setTextColor(R.id.widget_preview, colors.text)
            views.setTextColor(R.id.widget_empty, colors.secondary)
            views.setTextColor(R.id.widget_refresh, colors.accent)
            views.setInt(R.id.widget_choose, "setColorFilter", colors.accent)
            val adapter = Intent(context, PaperTodoWidgetService::class.java).putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
                .setData(Uri.parse("papertodo://widget/$id"))
            views.setRemoteAdapter(R.id.widget_list, adapter)
            views.setEmptyView(R.id.widget_list, R.id.widget_empty)
            val open = PendingIntent.getActivity(context, id, Intent(context, MainActivity::class.java),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            val picker = Intent(context, WidgetPaperPicker::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
            val choose = PendingIntent.getActivity(context, id, picker,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            views.setOnClickPendingIntent(R.id.widget_choose, choose)
            val selection = WidgetPaperPicker.selected(context, id)
            val card = selection?.let { choices[it] }
            views.setTextViewText(R.id.widget_title, if (selection == null) "PaperTodo"
                else card?.title ?: context.getString(R.string.widget_missing))
            val preview = card?.preview
            views.setViewVisibility(R.id.widget_tasks, if (preview == null) View.VISIBLE else View.GONE)
            views.setViewVisibility(R.id.widget_preview, if (preview == null) View.GONE else View.VISIBLE)
            views.setTextViewText(R.id.widget_preview, preview?.ifBlank { context.getString(R.string.widget_empty_note) })
            views.setOnClickPendingIntent(R.id.widget_preview, open)
            views.setTextViewText(R.id.widget_empty, when {
                selection == null -> context.getString(R.string.widget_empty)
                card == null -> context.getString(R.string.widget_missing_hint)
                else -> context.getString(R.string.widget_no_items)
            })
            showFeedback(views, id in refreshing)
            views.setOnClickPendingIntent(R.id.widget_title, open)
            views.setOnClickPendingIntent(R.id.widget_empty, if (selection != null && card == null) choose else open)
            val refresh = PendingIntent.getBroadcast(context, id,
                Intent(context, PaperTodoWidget::class.java).setAction(REFRESH).putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            views.setOnClickPendingIntent(R.id.widget_refresh, refresh)
            val toggle = PendingIntent.getBroadcast(context, id, Intent(context, PaperTodoWidget::class.java).setAction(TOGGLE),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE)
            views.setPendingIntentTemplate(R.id.widget_list, toggle)
            manager.updateAppWidget(id, views)
        }
    }
    override fun onDeleted(context: Context, ids: IntArray) {
        WidgetPaperPicker.clear(context, ids)
    }

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        if (intent.action == TOGGLE) {
            val paper = intent.getStringExtra("paperId") ?: return
            val item = intent.getStringExtra("itemId") ?: return
            try {
                CompanionCache.setDone(context, paper, item, intent.getBooleanExtra("done", true))
                refresh(context)
                CompanionNotifications.refresh(context)
                CompanionSyncJob.scheduleNow(context, manualRefresh = false)
            } catch (error: Exception) {
                android.util.Log.e("PaperTodoWidget", "Widget action was not committed", error)
            }
        } else if (intent.action == REFRESH) {
            val id = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
            if (id == AppWidgetManager.INVALID_APPWIDGET_ID) return
            val manager = AppWidgetManager.getInstance(context)
            if (!refreshing.add(id)) return
            val pending = goAsync()
            // This is a tap acknowledgement, independent of network completion.
            fun feedback(busy: Boolean) {
                val views = RemoteViews(context.packageName, R.layout.paper_todo_widget)
                showFeedback(views, busy)
                manager.partiallyUpdateAppWidget(id, views)
            }
            Handler(Looper.getMainLooper()).postDelayed({
                refreshing.remove(id)
                try { feedback(false) } finally { pending?.finish() }
            }, 1200)
            feedback(true)
            manager.notifyAppWidgetViewDataChanged(id, R.id.widget_list)
            CompanionSyncJob.scheduleNow(context, manualRefresh = true)
        }
    }
    companion object {
        private val refreshing = mutableSetOf<Int>()
        private fun showFeedback(views: RemoteViews, busy: Boolean) {
            views.setViewVisibility(R.id.widget_refresh, if (busy) View.GONE else View.VISIBLE)
            views.setViewVisibility(R.id.widget_progress, if (busy) View.VISIBLE else View.GONE)
        }
        private const val TOGGLE = "com.papertodo.mobile.WIDGET_SET_DONE"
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

class PaperTodoWidgetService : RemoteViewsService() {
    override fun onGetViewFactory(intent: Intent): RemoteViewsFactory = Factory(applicationContext,
        intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID))
    internal class Factory(val context: Context, val widgetId: Int) : RemoteViewsFactory {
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
            return RemoteViews(context.packageName, R.layout.paper_todo_widget_row).apply {
                setViewVisibility(R.id.widget_row_title, if (row.paperTitle.isEmpty()) View.GONE else View.VISIBLE)
                setTextViewText(R.id.widget_row_title, row.paperTitle)
                setTextColor(R.id.widget_row_title, palette.secondary)
                setTextColor(R.id.widget_row_text, if (row.done) palette.secondary else palette.text)
                setTextColor(R.id.widget_row_check, palette.accent)
                setTextViewText(R.id.widget_row_text, row.text)
                setTextViewText(R.id.widget_row_check, if (row.done) "✓" else "○")
                setInt(R.id.widget_row_text, "setPaintFlags", Paint.ANTI_ALIAS_FLAG or if (row.done) Paint.STRIKE_THRU_TEXT_FLAG else 0)
                setContentDescription(R.id.widget_row_check, context.getString(if (row.done) R.string.widget_undo else R.string.widget_complete))
                setOnClickFillInIntent(R.id.widget_row, Intent().putExtra("paperId", row.paperId).putExtra("itemId", row.id).putExtra("done", !row.done))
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
