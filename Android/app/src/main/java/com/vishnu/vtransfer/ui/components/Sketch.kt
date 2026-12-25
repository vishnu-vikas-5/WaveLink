package com.vishnu.vtransfer.ui.components

import android.provider.Settings
import androidx.compose.animation.core.*
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.PathMeasure
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay

// The hand-sketched look shared with the website and the other apps: ink borders, an offset
// shadow, serif headings, mono labels. Colours follow light and dark mode.

object Sketch {
    val ink: Color @Composable get() = MaterialTheme.colorScheme.onSurface
    val muted: Color @Composable get() = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.62f)
    val soft: Color @Composable get() = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.45f)
    val card: Color @Composable get() = if (isSystemInDarkTheme()) Color(0xFF1E1E21) else Color.White

    val heading: TextStyle @Composable get() = TextStyle(fontFamily = FontFamily.Serif, fontWeight = FontWeight.Bold, fontSize = 16.sp, color = ink)
    val label: TextStyle @Composable get() = TextStyle(fontFamily = FontFamily.Monospace, fontWeight = FontWeight.Medium, fontSize = 11.sp, letterSpacing = 0.4.sp, color = muted)
}

/** One card style everywhere: solid ink border and an offset shadow. `dashed` is for drop zones and notes. */
@Composable
fun Modifier.sketchCard(dashed: Boolean = false, radius: Dp = 18.dp, shadow: Boolean = !dashed, fill: Color? = null): Modifier {
    val ink = Sketch.ink
    val bg = fill ?: Sketch.card
    // A softer grey shadow in dark mode, like the Mac app; full ink in light mode.
    val shadowColor = if (isSystemInDarkTheme()) Color(0xFF6B6B6B) else ink
    val density = LocalDensity.current
    return this
        .drawBehind {
            val r = with(density) { radius.toPx() }
            // The card keeps 4 dp at the right and bottom for its shadow.
            val off = if (shadow) with(density) { 4.dp.toPx() } else 0f
            val box = Size(size.width - off, size.height - off)
            if (shadow) drawRoundRect(shadowColor, topLeft = Offset(off, off), size = box, cornerRadius = CornerRadius(r))
            drawRoundRect(bg, size = box, cornerRadius = CornerRadius(r))
            val w = with(density) { 2.dp.toPx() }
            drawRoundRect(
                ink, topLeft = Offset(w / 2, w / 2), size = Size(box.width - w, box.height - w), cornerRadius = CornerRadius(r),
                style = Stroke(width = w, pathEffect = if (dashed) PathEffect.dashPathEffect(floatArrayOf(18f, 12f)) else null)
            )
        }
        .padding(start = 0.dp, end = if (shadow) 4.dp else 0.dp, bottom = if (shadow) 4.dp else 0.dp)
}

/** A dashed inner row, like a device or a running transfer. */
@Composable
fun Modifier.sketchRow(): Modifier {
    val soft = Sketch.soft
    return this.drawBehind {
        val w = 1.5.dp.toPx()
        drawRoundRect(
            soft, topLeft = Offset(w / 2, w / 2), size = Size(size.width - w, size.height - w), cornerRadius = CornerRadius(12.dp.toPx()),
            style = Stroke(width = w, pathEffect = PathEffect.dashPathEffect(floatArrayOf(14f, 8f)))
        )
    }
}

/** True when the phone's "Remove animations" setting is on. */
@Composable
fun reduceMotion(): Boolean {
    val ctx = LocalContext.current
    return remember {
        Settings.Global.getFloat(ctx.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
    }
}

/** Slow entrance: fades and rises in after `delayMs`, once, when the screen opens. */
@Composable
fun Modifier.rise(delayMs: Int): Modifier {
    val still = reduceMotion()
    var shown by remember { mutableStateOf(still) }
    LaunchedEffect(Unit) { if (!still) { delay(delayMs.toLong()); shown = true } }
    val a by animateFloatAsState(if (shown) 1f else 0f, tween(700, easing = FastOutSlowInEasing), label = "rise-a")
    val y by animateFloatAsState(if (shown) 0f else 14f, tween(700, easing = FastOutSlowInEasing), label = "rise-y")
    val density = LocalDensity.current
    return this.graphicsLayer { alpha = a; translationY = with(density) { y.dp.toPx() } }
}

/** Launch loader: counts 0 to 100 while a packet travels from phone to laptop, then fades out. */
@Composable
fun LaunchLoader(onDone: () -> Unit) {
    val still = reduceMotion()
    val ink = Sketch.ink
    val progress = remember { Animatable(0f) }
    var fading by remember { mutableStateOf(false) }
    val fade by animateFloatAsState(if (fading) 0f else 1f, tween(600), label = "loader-fade")
    LaunchedEffect(Unit) {
        if (still) { onDone(); return@LaunchedEffect }
        progress.animateTo(1f, tween(1800, easing = CubicBezierEasing(0.33f, 1f, 0.68f, 1f)))
        delay(180)
        fading = true
        delay(600)
        onDone()
    }
    val t = rememberInfiniteTransition(label = "loader")
    val flow by t.animateFloat(0f, 1f, infiniteRepeatable(tween(1200, easing = LinearEasing)), label = "flow")
    val pkt by t.animateFloat(0f, 1f, infiniteRepeatable(tween(1600, easing = LinearEasing)), label = "pkt")
    val value = (progress.value * 100).toInt()

    Box(
        Modifier.fillMaxSize().alpha(fade).background(MaterialTheme.colorScheme.background),
        contentAlignment = Alignment.Center
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Canvas(Modifier.size(width = 280.dp, height = 109.dp)) {
                val s = size.width / 360f
                fun p(x: Float, y: Float) = Offset(x * s, y * s)
                val line = Stroke(width = 2.2f * s * 1.6f, cap = StrokeCap.Round, join = StrokeJoin.Round)
                drawRoundRect(ink, topLeft = p(18f, 34f), size = Size(50f * s, 86f * s), cornerRadius = CornerRadius(10f * s), style = line)
                drawLine(ink, p(38f, 110f), p(48f, 110f), strokeWidth = line.width, cap = StrokeCap.Round)
                drawRoundRect(ink, topLeft = p(266f, 44f), size = Size(76f * s, 52f * s), cornerRadius = CornerRadius(5f * s), style = line)
                drawLine(ink, p(252f, 106f), p(356f, 106f), strokeWidth = line.width, cap = StrokeCap.Round)
                val arc = Path().apply { moveTo(70f * s, 76f * s); cubicTo(130f * s, 10f * s, 210f * s, 10f * s, 264f * s, 68f * s) }
                drawPath(arc, ink.copy(alpha = 0.7f), style = Stroke(width = line.width, cap = StrokeCap.Round,
                    pathEffect = PathEffect.dashPathEffect(floatArrayOf(3f * s * 1.6f, 7f * s * 1.6f), -flow * 20f * s * 1.6f)))
                val m = PathMeasure().apply { setPath(arc, false) }
                listOf(0f to 1f, 0.5f to 0.45f).forEach { (phase, alpha) ->
                    val pos = m.getPosition(m.length * ((pkt + phase) % 1f))
                    drawRoundRect(ink.copy(alpha = alpha), topLeft = Offset(pos.x - 6f * s * 1.6f, pos.y - 4f * s * 1.6f),
                        size = Size(12f * s * 1.6f, 8f * s * 1.6f), cornerRadius = CornerRadius(2f * s))
                }
            }
            Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Text("$value", style = TextStyle(fontFamily = FontFamily.Serif, fontWeight = FontWeight.Bold, fontSize = 60.sp, color = ink))
                Text("%", style = Sketch.label.copy(fontSize = 16.sp, fontWeight = FontWeight.SemiBold), modifier = Modifier.padding(bottom = 10.dp))
            }
            Box(Modifier.size(width = 240.dp, height = 6.dp).border(1.5.dp, ink, RoundedCornerShape(4.dp))) {
                Box(Modifier.fillMaxHeight().fillMaxWidth(progress.value).background(ink, RoundedCornerShape(3.dp)))
            }
            Text("WAVELINK · GETTING READY ON THIS WI-FI", style = Sketch.label)
        }
    }
}
