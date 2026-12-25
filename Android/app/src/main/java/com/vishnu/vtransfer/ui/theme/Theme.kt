package com.vishnu.vtransfer.ui.theme

import android.app.Activity
import android.os.Build
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import android.content.Context
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext

private val LightColors = lightColorScheme(
    primary = WaveTeal,
    onPrimary = Color.White,
    secondary = WaveTealDark,
    background = WaveSurfaceLight,
    surface = WaveSurfaceLight,
    onBackground = WaveInk,
    onSurface = WaveInk,
    error = WaveError
)

private val DarkColors = darkColorScheme(
    primary = WaveTeal,
    onPrimary = WaveInk,
    secondary = WaveTealDark,
    background = WaveSurfaceDark,
    surface = WaveSurfaceDark,
    onBackground = Color.White,
    onSurface = Color.White,
    error = WaveError
)

/** Auto follows the phone's setting; Light and Dark override it. Kept in the app's preferences. */
enum class ThemeMode { AUTO, LIGHT, DARK }

object ThemeChoice {
    private const val PREFS = "wavelink_ui"
    private const val KEY = "theme_mode"
    var mode by mutableStateOf(ThemeMode.AUTO)
        private set

    fun load(context: Context) {
        val saved = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY, null)
        mode = ThemeMode.entries.firstOrNull { it.name == saved } ?: ThemeMode.AUTO
    }

    /** Auto, then Light, then Dark, then Auto again. */
    fun next(context: Context) {
        mode = ThemeMode.entries[(mode.ordinal + 1) % ThemeMode.entries.size]
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(KEY, mode.name).apply()
    }
}

/** True when the app is drawing in dark colours, whatever chose it. */
val LocalDarkTheme = staticCompositionLocalOf { false }

@Composable
fun WavelinkTheme(
    darkTheme: Boolean = when (ThemeChoice.mode) {
        ThemeMode.AUTO -> isSystemInDarkTheme()
        ThemeMode.LIGHT -> false
        ThemeMode.DARK -> true
    },
    dynamicColor: Boolean = false, // keep brand color consistent by default
    content: @Composable () -> Unit
) {
    val context = LocalContext.current
    val colorScheme = when {
        dynamicColor && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S ->
            if (darkTheme) dynamicDarkColorScheme(context) else dynamicLightColorScheme(context)
        darkTheme -> DarkColors
        else -> LightColors
    }

    CompositionLocalProvider(LocalDarkTheme provides darkTheme) {
        MaterialTheme(
            colorScheme = colorScheme,
            typography = WavelinkTypography,
            content = content
        )
    }
}
