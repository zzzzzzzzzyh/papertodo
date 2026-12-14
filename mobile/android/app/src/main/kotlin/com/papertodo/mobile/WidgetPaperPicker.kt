package com.papertodo.mobile

import android.app.Activity
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.os.Bundle
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.view.View
import android.widget.AdapterView
import android.widget.SeekBar
import android.widget.Spinner
import android.widget.TextView
import android.widget.ArrayAdapter
import android.widget.ListView
import android.widget.Toast

/** Each launcher instance owns its selection. Never infer it from list position. */
class WidgetPaperPicker : Activity() {
    private var editingId = AppWidgetManager.INVALID_APPWIDGET_ID
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val manager = AppWidgetManager.getInstance(this)
        val ids = manager.getAppWidgetIds(ComponentName(this, PaperTodoWidget::class.java)).sorted()
        val requested = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
        val papers = choices(this)
        val all = getString(R.string.widget_all)
        val restoredId = savedInstanceState?.getInt(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
        fun pick(id: Int) {
            editingId = id
            showSettings(manager, id, papers)
        }
        when {
            ids.isEmpty() -> {
                Toast.makeText(this, R.string.widget_add_first, Toast.LENGTH_LONG).show()
                finish()
            }
            restoredId != null && restoredId in ids -> pick(restoredId)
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

    override fun onSaveInstanceState(outState: Bundle) {
        outState.putInt(AppWidgetManager.EXTRA_APPWIDGET_ID, editingId)
        super.onSaveInstanceState(outState)
    }

    private fun showSettings(manager: AppWidgetManager, id: Int, cards: Map<String, Card>) {
        title = getString(R.string.widget_settings)
        setContentView(R.layout.widget_paper_settings)
        val previous = selected(this, id)
        val keys = listOf<String?>(null) + cards.keys + listOfNotNull(previous?.takeUnless(cards::containsKey))
        val paper = findViewById<Spinner>(R.id.widget_settings_paper)
        val palette = findViewById<Spinner>(R.id.widget_settings_palette)
        val opacity = findViewById<SeekBar>(R.id.widget_settings_opacity)
        val opacityLabel = findViewById<TextView>(R.id.widget_settings_opacity_label)
        val preview = findViewById<TextView>(R.id.widget_settings_preview)
        fun options(values: List<String>) =
            ArrayAdapter(this, android.R.layout.simple_spinner_item, values).apply {
                setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item)
            }
        paper.adapter = options(keys.map { key ->
            if (key == null) getString(R.string.widget_all) else cards[key]?.label ?: getString(R.string.widget_missing)
        })
        paper.setSelection(keys.indexOf(previous).coerceAtLeast(0))
        palette.adapter = options(WidgetPalette.entries.map { getString(it.label) })
        val saved = appearance(this, id)
        palette.setSelection(saved.palette.ordinal)
        opacity.progress = saved.opacity

        fun selection() = keys.getOrNull(paper.selectedItemPosition)
        fun style() = WidgetAppearance(WidgetPalette.entries.getOrNull(palette.selectedItemPosition)
            ?: WidgetPalette.SYSTEM, opacity.progress)
        fun updatePreview() {
            val choice = style()
            val key = selection()
            val title = if (key == null) getString(R.string.widget_all) else cards[key]?.title ?: getString(R.string.widget_missing)
            opacityLabel.text = getString(R.string.widget_opacity_value, choice.opacity)
            preview.text = getString(R.string.widget_preview_label, title)
            val colors = choice.palette.resolve(this)
            preview.setTextColor(colors.text)
            preview.background = GradientDrawable().apply {
                cornerRadius = 16 * resources.displayMetrics.density
                val surface = colors.surface
                setColor(Color.argb(choice.alpha, Color.red(surface), Color.green(surface), Color.blue(surface)))
            }
        }
        val updateOnSelect = object : AdapterView.OnItemSelectedListener {
            override fun onItemSelected(parent: AdapterView<*>, view: View?, position: Int, id: Long) = updatePreview()
            override fun onNothingSelected(parent: AdapterView<*>) = Unit
        }
        paper.onItemSelectedListener = updateOnSelect
        palette.onItemSelectedListener = updateOnSelect
        opacity.setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
            override fun onProgressChanged(bar: SeekBar, progress: Int, fromUser: Boolean) = updatePreview()
            override fun onStartTrackingTouch(bar: SeekBar) = Unit
            override fun onStopTrackingTouch(bar: SeekBar) = Unit
        })
        findViewById<View>(R.id.widget_settings_cancel).setOnClickListener { finish() }
        findViewById<View>(R.id.widget_settings_save).setOnClickListener {
            if (manager.getAppWidgetIds(ComponentName(this, PaperTodoWidget::class.java)).contains(id)) {
                save(this, id, selection(), style())
                PaperTodoWidget.refresh(this, intArrayOf(id))
            }
            finish()
        }
        updatePreview()
    }

    companion object {
        private fun preferences(context: Context) = context.getSharedPreferences("widget_papers", Context.MODE_PRIVATE)
        internal fun save(context: Context, id: Int, paperId: String?, style: WidgetAppearance) {
            preferences(context).edit().putString(id.toString(), paperId)
                .putString("palette:$id", style.palette.name)
                .putInt("opacity:$id", style.opacity.coerceIn(0, 100)).apply()
        }
        internal fun appearance(context: Context, id: Int): WidgetAppearance {
            val saved = preferences(context)
            val name = saved.getString("palette:$id", null)
            return WidgetAppearance(WidgetPalette.entries.firstOrNull { it.name == name } ?: WidgetPalette.SYSTEM,
                saved.getInt("opacity:$id", 100).coerceIn(0, 100))
        }
        fun selected(context: Context, id: Int): String? = preferences(context).getString(id.toString(), null)
        fun clear(context: Context, ids: IntArray) {
            val edit = preferences(context).edit()
            for (id in ids) edit.remove(id.toString()).remove("palette:$id").remove("opacity:$id")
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
