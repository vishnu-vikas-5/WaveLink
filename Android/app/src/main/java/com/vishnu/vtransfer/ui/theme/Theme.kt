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

@Composable
fun WavelinkTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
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

    MaterialTheme(
        colorScheme = colorScheme,
        typography = WavelinkTypography,
        content = content
    )
}
