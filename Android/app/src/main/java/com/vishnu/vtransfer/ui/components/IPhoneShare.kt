package com.vishnu.vtransfer.ui.components

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.PhoneIphone
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.vishnu.vtransfer.security.QRCodeGenerator
import com.vishnu.vtransfer.state.AppViewModel

/** The iPhone / browser page controls: QR code, shared files, stop. Used on the home screen and in Settings. */
@Composable
fun IPhoneShareContent(viewModel: AppViewModel, localIP: String, showQrAtStart: Boolean = false) {
    val shared by viewModel.v2.webShared.collectAsState()
    var link by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(showQrAtStart) {
        if (showQrAtStart && link == null) link = viewModel.v2.newBrowserLink(localIP)
    }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        if (uris.isNotEmpty()) viewModel.v2.shareWithBrowser(uris)
    }
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Text(
            "Point the iPhone camera at the code. Both devices must be on the same Wi-Fi. The page is not encrypted, so only use it on a network you trust. Keep the iPhone screen on until it finishes.",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
        link?.let { url ->
            val bmp = remember(url) { QRCodeGenerator.generateBitmap(url, 600, 600).asImageBitmap() }
            Box(
                Modifier.fillMaxWidth(),
                contentAlignment = Alignment.Center
            ) {
                Image(
                    bmp,
                    contentDescription = "QR code for the WaveLink browser page",
                    modifier = Modifier.size(220.dp).clip(RoundedCornerShape(16.dp)).background(Color.White).padding(10.dp)
                )
            }
            Text("Works once, for 10 minutes. You will be asked to allow the iPhone.", style = MaterialTheme.typography.bodySmall)
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(onClick = { link = viewModel.v2.newBrowserLink(localIP) }) { Text(if (link == null) "Show QR code" else "New QR code") }
            OutlinedButton(onClick = { picker.launch(arrayOf("*/*")) }) { Text("Add files") }
        }
        if (shared.isEmpty()) {
            Text("No files shared yet. The iPhone can still send files to this phone.", style = MaterialTheme.typography.bodySmall)
        } else {
            Text("Shared with the iPhone:", style = MaterialTheme.typography.labelMedium)
            shared.forEach { Text(it, style = MaterialTheme.typography.bodyMedium, maxLines = 1) }
        }
        if (shared.isNotEmpty() || link != null) {
            TextButton(onClick = { viewModel.v2.stopBrowserSharing(); link = null }) { Text("Stop sharing") }
        }
    }
}

/** Easy-to-find entry on the home screen. */
@Composable
fun ConnectIPhoneCard(modifier: Modifier = Modifier, onClick: () -> Unit) {
    // Filled ink card: the one call to action on the screen.
    val ink = Sketch.ink
    val paper = MaterialTheme.colorScheme.surface
    Row(
        modifier
            .fillMaxWidth()
            .sketchCard(fill = ink)
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Icon(Icons.Filled.PhoneIphone, contentDescription = null, tint = paper)
        Column(Modifier.weight(1f)) {
            Text("Connect an iPhone", style = Sketch.heading.copy(fontSize = 15.sp, color = paper))
            Text("No app needed: scan a QR code with the camera", style = MaterialTheme.typography.bodySmall, color = paper.copy(alpha = 0.8f))
        }
        Icon(Icons.Filled.ChevronRight, contentDescription = null, tint = paper)
    }
}

@Composable
fun ConnectIPhoneDialog(viewModel: AppViewModel, localIP: String, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        icon = { Icon(Icons.Filled.PhoneIphone, contentDescription = null) },
        title = { Text("Connect an iPhone") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                IPhoneShareContent(viewModel, localIP, showQrAtStart = true)
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Done") } }
    )
}
