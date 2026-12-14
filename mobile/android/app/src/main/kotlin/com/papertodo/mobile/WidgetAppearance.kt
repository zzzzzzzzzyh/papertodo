package com.papertodo.mobile

import android.graphics.Color
import android.content.Context
import android.content.res.Configuration
import androidx.annotation.StringRes

internal enum class WidgetPalette(
    @StringRes val label: Int,
    val surface: Int,
    val text: Int,
    val secondary: Int,
    val accent: Int,
) {
    SYSTEM(R.string.widget_palette_system, 0, 0, 0, 0),
    PAPER(R.string.widget_palette_paper, Color.WHITE, 0xFF222222.toInt(), 0xFF52575E.toInt(), 0xFF245BC2.toInt()),
    SAND(R.string.widget_palette_sand, 0xFFFFF2D8.toInt(), 0xFF302619.toInt(), 0xFF66513C.toInt(), 0xFF865322.toInt()),
    MINT(R.string.widget_palette_mint, 0xFFE6F4EA.toInt(), 0xFF192F23.toInt(), 0xFF415C4A.toInt(), 0xFF236144.toInt()),
    BLUE(R.string.widget_palette_blue, 0xFFE9F2FF.toInt(), 0xFF1B2D47.toInt(), 0xFF455B78.toInt(), 0xFF245BC2.toInt()),
    DARK(R.string.widget_palette_dark, 0xFF252832.toInt(), 0xFFF6F7FB.toInt(), 0xFFD0D4DF.toInt(), 0xFFAEC8FF.toInt());

    fun resolve(context: Context): WidgetPalette {
        if (this != SYSTEM) return this
        val mode = context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK
        return if (mode == Configuration.UI_MODE_NIGHT_YES) DARK else PAPER
    }
}

internal data class WidgetAppearance(
    val palette: WidgetPalette = WidgetPalette.SYSTEM,
    val opacity: Int = 100,
) {
    val alpha: Int get() = (opacity.coerceIn(0, 100) * 255 + 50) / 100
}
