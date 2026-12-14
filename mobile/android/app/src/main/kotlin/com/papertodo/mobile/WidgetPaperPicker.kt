package com.papertodo.mobile

import android.app.Activity
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.os.Bundle
import android.widget.ArrayAdapter
import android.widget.ListView
import android.widget.Toast

/** Each launcher instance owns its selection. Never infer it from list position. */
class WidgetPaperPicker : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val manager = AppWidgetManager.getInstance(this)
        val ids = manager.getAppWidgetIds(ComponentName(this, PaperTodoWidget::class.java)).sorted()
        val requested = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
        val papers = choices(this)
        val all = getString(R.string.widget_all)
        fun pick(id: Int) {
            title = getString(R.string.widget_choose)
            val keys = listOf<String?>(null) + papers.keys
            val list = ListView(this)
            list.choiceMode = ListView.CHOICE_MODE_SINGLE
            list.adapter = ArrayAdapter(this, android.R.layout.simple_list_item_single_choice, listOf(all) + papers.values.map { it.label })
            val index = keys.indexOf(selected(this, id))
            if (index >= 0) list.setItemChecked(index, true)
            list.setOnItemClickListener { _, _, position, _ ->
                select(this, id, keys[position])
                val updated = intArrayOf(id)
                PaperTodoWidget().onUpdate(this, manager, updated)
                manager.notifyAppWidgetViewDataChanged(id, R.id.widget_list)
                finish()
            }
            setContentView(list)
        }
        when {
            ids.isEmpty() -> {
                Toast.makeText(this, R.string.widget_add_first, Toast.LENGTH_LONG).show()
                finish()
            }
            requested in ids -> pick(requested)
            ids.size == 1 -> pick(ids.first())
            else -> {
                title = getString(R.string.widget_pick_instance)
                val labels = ids.mapIndexed { index, id ->
                    val key = selected(this, id)
                    val name = if (key == null) all else papers[key]?.label ?: getString(R.string.widget_missing)
                    getString(R.string.widget_instance, index + 1, name)
                }
                val list = ListView(this)
                list.adapter = ArrayAdapter(this, android.R.layout.simple_list_item_1, labels)
                list.setOnItemClickListener { _, _, position, _ -> pick(ids[position]) }
                setContentView(list)
            }
        }
    }

    companion object {
        private fun preferences(context: Context) = context.getSharedPreferences("widget_papers", Context.MODE_PRIVATE)
        fun select(context: Context, id: Int, paperId: String?) {
            preferences(context).edit().putString(id.toString(), paperId).apply()
        }
        fun selected(context: Context, id: Int): String? = preferences(context).getString(id.toString(), null)
        fun clear(context: Context, ids: IntArray) {
            val edit = preferences(context).edit()
            for (id in ids) edit.remove(id.toString())
            edit.apply()
        }
        data class Card(val title: String, val label: String, val preview: String?)
        fun choices(context: Context): Map<String, Card> {
            val papers = CompanionCache.state(context).optJSONArray("papers") ?: return emptyMap()
            return buildMap {
                for (index in 0 until papers.length()) {
                    val paper = papers.optJSONObject(index) ?: continue
                    val id = paper.optString("id")
                    if (id.isEmpty()) continue
                    val note = paper.optString("type") == "note"
                    val type = context.getString(if (note) R.string.widget_note else R.string.widget_todo)
                    val title = paper.optString("title").ifBlank { type }
                    put(id, Card(title, "$type · $title", if (note) paper.optString("preview") else null))
                }
            }
        }
    }
}
