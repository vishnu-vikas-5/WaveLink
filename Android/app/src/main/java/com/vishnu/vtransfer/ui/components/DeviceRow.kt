package com.vishnu.vtransfer.ui.components

import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.vishnu.vtransfer.model.Device
import com.vishnu.vtransfer.model.DeviceKind

@Composable
fun DeviceRow(
    device: Device,
    modifier: Modifier = Modifier,
    onSelect: (() -> Unit)? = null
) {
    val initials = device.name.split(Regex("[^\\p{L}\\p{N}]+")).filter { it.isNotEmpty() }.take(2)
        .joinToString("") { it.take(1) }.uppercase().ifEmpty { "?" }
    Row(
        modifier = modifier
            .fillMaxWidth()
            .sketchRow()
            .clickable(enabled = onSelect != null) { onSelect?.invoke() }
            .padding(horizontal = 10.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Box(
            Modifier.size(36.dp).border(1.5.dp, Sketch.ink, CircleShape),
            contentAlignment = Alignment.Center
        ) {
            Text(initials, style = Sketch.label.copy(color = Sketch.ink, fontWeight = FontWeight.Bold, fontSize = 12.sp))
        }

        Column(modifier = Modifier.weight(1f)) {
            Text(device.name, style = Sketch.heading.copy(fontSize = 15.sp), maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(if (device.kind == DeviceKind.MAC) "MAC" else "ANDROID", style = Sketch.label)
        }

        if (device.isTrusted) {
            Icon(Icons.Filled.CheckCircle, contentDescription = "Paired", tint = Sketch.ink, modifier = Modifier.size(18.dp))
        }

        // Bordered button with an offset shadow, 44 dp tall so it is easy to hit.
        Box(
            Modifier
                .heightIn(min = 48.dp)
                .sketchCard(radius = 10.dp)
                .clickable { onSelect?.invoke() }
                .padding(horizontal = 14.dp, vertical = 12.dp),
            contentAlignment = Alignment.Center
        ) {
            Text("Send →", fontWeight = FontWeight.Bold, fontSize = 13.sp, color = Sketch.ink)
        }
    }
}
