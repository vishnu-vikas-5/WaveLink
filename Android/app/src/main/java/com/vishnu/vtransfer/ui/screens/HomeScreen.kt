package com.vishnu.vtransfer.ui.screens

import android.Manifest
import android.content.pm.PackageManager
import android.graphics.Bitmap
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.*
import androidx.compose.animation.core.*
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.NetworkCheck
import androidx.compose.material.icons.filled.QrCodeScanner
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.SwapHoriz
import androidx.compose.material.icons.filled.UploadFile
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.lifecycle.viewmodel.compose.viewModel
import com.google.mlkit.vision.barcode.BarcodeScanning
import com.google.mlkit.vision.common.InputImage
import com.vishnu.vtransfer.model.DeviceKind
import com.vishnu.vtransfer.model.TransferItem
import com.vishnu.vtransfer.state.AppViewModel
import com.vishnu.vtransfer.ui.components.DeviceRow
import com.vishnu.vtransfer.ui.components.ConnectIPhoneCard
import com.vishnu.vtransfer.ui.components.ConnectIPhoneDialog
import com.vishnu.vtransfer.ui.components.LaunchLoader
import com.vishnu.vtransfer.ui.components.Sketch
import com.vishnu.vtransfer.ui.components.rise
import com.vishnu.vtransfer.ui.components.sketchCard
import com.vishnu.vtransfer.ui.components.sketchRow
import com.vishnu.vtransfer.model.TransferState
import com.vishnu.vtransfer.model.clockText
import androidx.compose.foundation.clickable
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.sp
import androidx.compose.material.icons.filled.PhoneIphone
import androidx.compose.material.icons.filled.Timer
import androidx.compose.material.icons.filled.BrightnessAuto
import androidx.compose.material.icons.filled.LightMode
import androidx.compose.material.icons.filled.DarkMode
import com.vishnu.vtransfer.ui.theme.ThemeChoice
import com.vishnu.vtransfer.ui.theme.ThemeMode

private var launchLoaderShown = false

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HomeScreen(
    viewModel: AppViewModel = viewModel(),
    onOpenSettings: () -> Unit = {}
) {
    val uiState by viewModel.uiState.collectAsState()
    val context = LocalContext.current

    var showScanPinDialog by remember { mutableStateOf(false) }
    var showIPConnectDialog by remember { mutableStateOf(false) }
    var showIPhoneDialog by remember { mutableStateOf(false) }
    var pinInput by remember { mutableStateOf("") }
    var ipInput by remember { mutableStateOf("") }
    var pendingTargetDevice by remember { mutableStateOf<com.vishnu.vtransfer.model.Device?>(null) }

    val filePicker = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenMultipleDocuments()
    ) { uris ->
        if (uris.isNotEmpty()) {
            viewModel.onFilesSelected(uris)
            pendingTargetDevice?.let { target ->
                viewModel.sendStagedFilesTo(target)
                pendingTargetDevice = null
            }
        }
    }

    val cameraQrLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.TakePicturePreview()
    ) { bitmap: Bitmap? ->
        if (bitmap != null) {
            try {
                val image = InputImage.fromBitmap(bitmap, 0)
                val scanner = BarcodeScanning.getClient()
                scanner.process(image)
                    .addOnSuccessListener { barcodes ->
                        val qrCode = barcodes.firstOrNull()?.rawValue
                        if (qrCode != null) {
                            viewModel.parseScannedQr(qrCode)
                        } else {
                            showScanPinDialog = true
                        }
                    }
                    .addOnFailureListener {
                        showScanPinDialog = true
                    }
            } catch (e: Exception) {
                showScanPinDialog = true
            }
        }
    }

    val cameraPermissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission()
    ) { isGranted ->
        if (isGranted) {
            try {
                cameraQrLauncher.launch(null)
            } catch (e: Exception) {
                showScanPinDialog = true
            }
        } else {
            showScanPinDialog = true
        }
    }

    val openCameraScannerSafe = {
        val permissionCheck = ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA)
        if (permissionCheck == PackageManager.PERMISSION_GRANTED) {
            try {
                cameraQrLauncher.launch(null)
            } catch (e: Exception) {
                showScanPinDialog = true
            }
        } else {
            cameraPermissionLauncher.launch(Manifest.permission.CAMERA)
        }
    }

    val targetMacDevice = uiState.nearbyDevices.firstOrNull { it.kind == DeviceKind.MAC } ?: uiState.nearbyDevices.firstOrNull()
    // The launch loader plays once per app start, not each time you come back from Settings.
    var loaded by remember { mutableStateOf(launchLoaderShown) }

    Box(Modifier.fillMaxSize()) {
    if (loaded) Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Box(
                            Modifier.size(38.dp).sketchCard(dashed = true, radius = 10.dp, fill = Color.Transparent),
                            contentAlignment = Alignment.Center
                        ) {
                            Icon(Icons.Filled.SwapHoriz, contentDescription = null, tint = Sketch.ink, modifier = Modifier.size(20.dp))
                        }
                        Spacer(modifier = Modifier.width(10.dp))
                        Column {
                            Text("WaveLink", style = Sketch.heading.copy(fontSize = 20.sp))
                            Text("ON WI-FI · ${uiState.localIP}", style = Sketch.label)
                        }
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = Color.Transparent),
                actions = {
                    val themeCtx = androidx.compose.ui.platform.LocalContext.current
                    IconButton(onClick = { ThemeChoice.next(themeCtx) }) {
                        when (ThemeChoice.mode) {
                            ThemeMode.AUTO -> Icon(Icons.Filled.BrightnessAuto, contentDescription = "Theme: Auto. Change theme")
                            ThemeMode.LIGHT -> Icon(Icons.Filled.LightMode, contentDescription = "Theme: Light. Change theme")
                            ThemeMode.DARK -> Icon(Icons.Filled.DarkMode, contentDescription = "Theme: Dark. Change theme")
                        }
                    }
                    IconButton(onClick = { viewModel.refreshNetwork() }) {
                        Icon(Icons.Filled.Refresh, contentDescription = "Refresh Network")
                    }
                    IconButton(onClick = { showIPConnectDialog = true }) {
                        Icon(Icons.Filled.NetworkCheck, contentDescription = "Direct IP")
                    }
                    IconButton(onClick = { openCameraScannerSafe() }) {
                        Icon(Icons.Filled.QrCodeScanner, contentDescription = "Scan Camera QR")
                    }
                    IconButton(onClick = onOpenSettings) {
                        Icon(Icons.Filled.Settings, contentDescription = "Settings")
                    }
                }
            )
        }
    ) { padding ->
        Column(
            modifier = Modifier
                .padding(padding)
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            SelectFilesButton(modifier = Modifier.rise(60), onClick = {
                pendingTargetDevice = targetMacDevice
                filePicker.launch(arrayOf("*/*"))
            })

            ConnectIPhoneCard(modifier = Modifier.rise(280), onClick = { showIPhoneDialog = true })

            AnimatedVisibility(
                visible = uiState.stagedUris.isNotEmpty(),
                enter = fadeIn() + expandVertically(),
                exit = fadeOut() + shrinkVertically()
            ) {
                StagedFilesCard(
                    stagedCount = uiState.stagedUris.size,
                    targetDeviceName = targetMacDevice?.name ?: "Mac",
                    onClear = { viewModel.clearStagedFiles() },
                    onSend = {
                        if (targetMacDevice != null) {
                            viewModel.sendStagedFilesTo(targetMacDevice)
                        } else {
                            showIPConnectDialog = true
                        }
                    }
                )
            }

            AnimatedVisibility(
                visible = uiState.activeTransfers.isNotEmpty() || uiState.transferHistory.isNotEmpty(),
                enter = fadeIn(tween(500)) + expandVertically(tween(500)),
                exit = fadeOut() + shrinkVertically()
            ) {
                ActiveTransfersSection(
                    transfers = uiState.activeTransfers,
                    history = uiState.transferHistory,
                    onCancel = { viewModel.cancelTransfer(it) },
                    onClearAll = { viewModel.clearAllTransfers() }
                )
            }

            NearbyDevicesSection(
                modifier = Modifier.rise(500),
                devices = uiState.nearbyDevices,
                onSelectDevice = { device ->
                    if (uiState.stagedUris.isNotEmpty()) {
                        viewModel.sendStagedFilesTo(device)
                    } else {
                        pendingTargetDevice = device
                        filePicker.launch(arrayOf("*/*"))
                    }
                },
                onConnectIP = { showIPConnectDialog = true }
            )

            SecurityBadge(Modifier.rise(720))
        }
    }
    if (!loaded) LaunchLoader(onDone = { launchLoaderShown = true; loaded = true })
    }

    if (showIPhoneDialog) {
        ConnectIPhoneDialog(viewModel, uiState.localIP, onDismiss = { showIPhoneDialog = false })
    }

    if (showIPConnectDialog) {
        AlertDialog(
            onDismissRequest = { showIPConnectDialog = false },
            title = { Text("Connect Device by IP") },
            text = {
                Column {
                    Text("Enter Mac Local IP Address:")
                    Spacer(modifier = Modifier.height(8.dp))
                    OutlinedTextField(
                        value = ipInput,
                        onValueChange = { ipInput = it },
                        placeholder = { Text("e.g. 192.168.1.10") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                }
            },
            confirmButton = {
                Button(onClick = {
                    val dev = viewModel.addManualDevice(ipInput)
                    showIPConnectDialog = false
                    if (uiState.stagedUris.isNotEmpty()) {
                        viewModel.sendStagedFilesTo(dev)
                    } else {
                        pendingTargetDevice = dev
                        filePicker.launch(arrayOf("*/*"))
                    }
                }) {
                    Text("Connect & Send")
                }
            },
            dismissButton = {
                TextButton(onClick = { showIPConnectDialog = false }) {
                    Text("Cancel")
                }
            }
        )
    }

    if (showScanPinDialog) {
        AlertDialog(
            onDismissRequest = { showScanPinDialog = false },
            title = { Text("Connect by IP") },
            text = {
                Column {
                    Text("Enter Mac Local IP Address:")
                    Spacer(modifier = Modifier.height(8.dp))
                    OutlinedTextField(
                        value = pinInput,
                        onValueChange = { pinInput = it },
                        placeholder = { Text("e.g. 192.168.1.10") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                }
            },
            confirmButton = {
                Button(onClick = {
                    viewModel.addManualDevice(pinInput)
                    showScanPinDialog = false
                }) {
                    Text("Connect")
                }
            },
            dismissButton = {
                TextButton(onClick = { showScanPinDialog = false }) {
                    Text("Cancel")
                }
            }
        )
    }
}

@Composable
private fun SelectFilesButton(modifier: Modifier = Modifier, onClick: () -> Unit) {
    Column(
        modifier = modifier
            .fillMaxWidth()
            .height(124.dp)
            .sketchCard(dashed = true)
            .clickable(onClick = onClick),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center
    ) {
        Icon(Icons.Filled.UploadFile, contentDescription = null, modifier = Modifier.size(26.dp), tint = Sketch.ink)
        Spacer(modifier = Modifier.height(8.dp))
        Text("Choose files to send", style = Sketch.heading.copy(fontSize = 18.sp))
        Text("Any size, checked before it is saved", style = MaterialTheme.typography.bodySmall, color = Sketch.muted)
    }
}

@Composable
private fun StagedFilesCard(
    stagedCount: Int,
    targetDeviceName: String,
    onClear: () -> Unit,
    onSend: () -> Unit
) {
    Card(
        modifier = Modifier.fillMaxWidth(),
        colors = CardDefaults.cardColors(
            containerColor = MaterialTheme.colorScheme.surfaceVariant
        ),
        shape = RoundedCornerShape(16.dp)
    ) {
        Column(modifier = Modifier.padding(14.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Filled.Description, contentDescription = null, tint = MaterialTheme.colorScheme.primary)
                    Spacer(modifier = Modifier.width(8.dp))
                    Text("$stagedCount Files Selected", fontWeight = FontWeight.Bold)
                }
                IconButton(onClick = onClear) {
                    Icon(Icons.Filled.Close, contentDescription = "Clear")
                }
            }

            Spacer(modifier = Modifier.height(10.dp))
            Button(
                onClick = onSend,
                modifier = Modifier.fillMaxWidth(),
                shape = RoundedCornerShape(12.dp)
            ) {
                Icon(Icons.AutoMirrored.Filled.Send, contentDescription = null, modifier = Modifier.size(18.dp))
                Spacer(modifier = Modifier.width(8.dp))
                Text("Send to $targetDeviceName", fontWeight = FontWeight.Bold)
            }
        }
    }
}

@Composable
private fun ActiveTransfersSection(
    transfers: List<TransferItem>,
    history: List<TransferItem>,
    onCancel: (String) -> Unit,
    onClearAll: () -> Unit
) {
    val running = transfers.filter { it.state == TransferState.IN_PROGRESS }
    val finished = (transfers.filter { it.state != TransferState.IN_PROGRESS } + history).distinctBy { it.id }
    // Ticks once a second so the timer moves.
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(running.isNotEmpty()) {
        while (running.isNotEmpty()) { now = System.currentTimeMillis(); kotlinx.coroutines.delay(1000) }
    }
    Column(
        Modifier.fillMaxWidth().sketchCard().padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
            Text("Transfers", style = Sketch.heading)
            Text("DOWNLOADS / WAVELINK", style = Sketch.label)
        }
        running.forEach { item -> RunningRow(item, now, onCancel) }
        if (finished.isNotEmpty()) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                Text("RECENT", style = Sketch.label)
                OutlinedButton(onClick = onClearAll, modifier = Modifier.heightIn(min = 44.dp), shape = RoundedCornerShape(10.dp),
                    border = androidx.compose.foundation.BorderStroke(1.5.dp, Sketch.ink)) {
                    Text("Clear history", color = Sketch.ink, fontWeight = FontWeight.Bold)
                }
            }
            finished.take(30).forEach { item -> FinishedRow(item) }
        }
    }
}

@Composable
private fun RunningRow(item: TransferItem, now: Long, onCancel: (String) -> Unit) {
    val animated by animateFloatAsState(item.fractionComplete, tween(600), label = "progress")
    Column(Modifier.fillMaxWidth().sketchRow().padding(12.dp), verticalArrangement = Arrangement.spacedBy(7.dp)) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text("${if (item.isIncoming) "Receiving" else "Sending"} ${item.fileName}", fontWeight = FontWeight.SemiBold,
                maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            Text("%.2f / %.2f GB".format(item.bytesTransferred / 1e9, item.totalBytes / 1e9), style = Sketch.label.copy(color = Sketch.ink))
        }
        Box(Modifier.fillMaxWidth().height(10.dp).border(1.5.dp, Sketch.ink, RoundedCornerShape(6.dp))) {
            Box(Modifier.fillMaxHeight().fillMaxWidth(animated).background(Sketch.ink, RoundedCornerShape(6.dp)))
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Icon(Icons.Filled.Timer, contentDescription = null, modifier = Modifier.size(14.dp), tint = Sketch.ink)
                Text("${clockText(item.elapsedSecs(now))} elapsed", style = Sketch.label.copy(color = Sketch.ink, fontWeight = FontWeight.SemiBold, fontSize = 12.sp))
            }
            val left = item.secsLeft
            Text("%.1f MB/s".format(item.speedBytesPerSec / 1e6) + (if (left != null) " · ~${clockText(left)} left" else ""),
                style = Sketch.label.copy(fontSize = 12.sp))
        }
        if (item.cancellable) {
            OutlinedButton(onClick = { onCancel(item.id) }, modifier = Modifier.align(Alignment.End).heightIn(min = 44.dp),
                shape = RoundedCornerShape(10.dp), border = androidx.compose.foundation.BorderStroke(1.5.dp, Sketch.ink)) {
                Text("Cancel", color = Sketch.ink, fontWeight = FontWeight.Bold)
            }
        }
    }
}

@Composable
private fun FinishedRow(item: TransferItem) {
    val tail = when (item.state) {
        TransferState.COMPLETED -> item.tookSecs?.let { "TOOK ${clockText(it)} · %.1f MB/s · VERIFIED".format(item.speedBytesPerSec / 1e6) } ?: "DONE"
        TransferState.CANCELLED -> if (item.message == null) "CANCELLED" else "CANCELLED BY THE OTHER DEVICE"
        else -> "DID NOT FINISH"
    }
    Column(Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
        Text("${if (item.state == TransferState.COMPLETED) "✓" else "✕"}  ${if (item.isIncoming) "Received" else "Sent"} ${item.fileName}",
            style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text(tail, style = Sketch.label)
    }
}

@Composable
private fun NearbyDevicesSection(
    modifier: Modifier = Modifier,
    devices: List<com.vishnu.vtransfer.model.Device>,
    onSelectDevice: (com.vishnu.vtransfer.model.Device) -> Unit,
    onConnectIP: () -> Unit
) {
    Column(modifier.fillMaxWidth().sketchCard().padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
            Text("Nearby devices", style = Sketch.heading)
            if (devices.isNotEmpty()) Text("${devices.size} FOUND", style = Sketch.label)
            else Text("DIRECT IP", style = Sketch.label.copy(color = Sketch.ink), modifier = Modifier.clickable(onClick = onConnectIP).padding(8.dp))
        }
        if (devices.isEmpty()) {
            val t = rememberInfiniteTransition(label = "radar")
            val turn by t.animateFloat(0f, 360f, infiniteRepeatable(tween(12000, easing = LinearEasing)), label = "turn")
            val ink = Sketch.ink
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                androidx.compose.foundation.Canvas(Modifier.size(56.dp)) {
                    val c = center
                    val dash = androidx.compose.ui.graphics.PathEffect.dashPathEffect(floatArrayOf(8f, 8f), turn)
                    drawCircle(ink.copy(alpha = 0.5f), radius = size.minDimension * 0.46f, center = c,
                        style = androidx.compose.ui.graphics.drawscope.Stroke(width = 2f, pathEffect = dash))
                    drawCircle(ink.copy(alpha = 0.6f), radius = size.minDimension * 0.30f, center = c,
                        style = androidx.compose.ui.graphics.drawscope.Stroke(width = 2f, pathEffect = androidx.compose.ui.graphics.PathEffect.dashPathEffect(floatArrayOf(6f, 8f))))
                    drawCircle(ink, radius = size.minDimension * 0.12f, center = c, style = androidx.compose.ui.graphics.drawscope.Stroke(width = 3f))
                    drawCircle(ink, radius = 5f, center = c)
                }
                Column {
                    Text("Looking for devices", style = Sketch.heading.copy(fontSize = 15.sp))
                    Text("Keep WaveLink open on the other device, on this Wi-Fi.", style = MaterialTheme.typography.bodySmall, color = Sketch.muted)
                }
            }
        } else {
            devices.forEach { device ->
                DeviceRow(device = device, onSelect = { onSelectDevice(device) })
            }
        }
    }
}

@Composable
private fun SecurityBadge(modifier: Modifier = Modifier) {
    Row(
        modifier = modifier.fillMaxWidth().padding(vertical = 4.dp),
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(Icons.Filled.Lock, contentDescription = null, tint = Sketch.ink, modifier = Modifier.size(14.dp))
        Spacer(modifier = Modifier.width(6.dp))
        Text("Encrypted between WaveLink apps", style = MaterialTheme.typography.labelSmall, color = Sketch.muted)
    }
}
