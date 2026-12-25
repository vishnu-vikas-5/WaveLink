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

    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(
                            Icons.Filled.SwapHoriz,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.primary
                        )
                        Spacer(modifier = Modifier.width(8.dp))
                        Column {
                            Text("WaveLink", fontWeight = FontWeight.Bold, style = MaterialTheme.typography.titleMedium)
                            Text("Local IP: ${uiState.localIP}", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                },
                actions = {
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
                .padding(16.dp)
                .fillMaxSize(),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            SelectFilesButton(onClick = {
                pendingTargetDevice = targetMacDevice
                filePicker.launch(arrayOf("*/*"))
            })

            ConnectIPhoneCard(onClick = { showIPhoneDialog = true })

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
                visible = uiState.activeTransfers.isNotEmpty(),
                enter = fadeIn() + expandVertically(),
                exit = fadeOut() + shrinkVertically()
            ) {
                ActiveTransfersSection(
                    transfers = uiState.activeTransfers,
                    onClearAll = { viewModel.clearAllTransfers() }
                )
            }

            NearbyDevicesSection(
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

            Spacer(modifier = Modifier.weight(1f))
            SecurityBadge()
        }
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
private fun SelectFilesButton(onClick: () -> Unit) {
    val infiniteTransition = rememberInfiniteTransition(label = "pulse")
    val borderAlpha by infiniteTransition.animateFloat(
        initialValue = 0.3f,
        targetValue = 0.8f,
        animationSpec = infiniteRepeatable(
            animation = tween(1500, easing = FastOutSlowInEasing),
            repeatMode = RepeatMode.Reverse
        ),
        label = "alpha"
    )

    Card(
        onClick = onClick,
        modifier = Modifier
            .fillMaxWidth()
            .height(130.dp)
            .border(
                width = 2.dp,
                brush = Brush.horizontalGradient(
                    colors = listOf(
                        MaterialTheme.colorScheme.primary.copy(alpha = borderAlpha),
                        MaterialTheme.colorScheme.tertiary.copy(alpha = borderAlpha)
                    )
                ),
                shape = RoundedCornerShape(20.dp)
            ),
        colors = CardDefaults.cardColors(
            containerColor = MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.85f)
        ),
        shape = RoundedCornerShape(20.dp)
    ) {
        Column(
            modifier = Modifier.fillMaxSize(),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center
        ) {
            Box(
                modifier = Modifier
                    .size(54.dp)
                    .clip(CircleShape)
                    .background(MaterialTheme.colorScheme.primary.copy(alpha = 0.2f)),
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    Icons.Filled.UploadFile,
                    contentDescription = null,
                    modifier = Modifier.size(32.dp),
                    tint = MaterialTheme.colorScheme.onPrimaryContainer
                )
            }
            Spacer(modifier = Modifier.height(10.dp))
            Text(
                "Select Files to Send",
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onPrimaryContainer
            )
        }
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
    onClearAll: () -> Unit
) {
    Column {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text("Active Transfers", style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            TextButton(onClick = onClearAll) {
                Text("Clear")
            }
        }

        transfers.forEach { item ->
            val animatedProgress by animateFloatAsState(
                targetValue = item.fractionComplete,
                animationSpec = spring(stiffness = Spring.StiffnessLow),
                label = "progress"
            )

            Card(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 4.dp),
                shape = RoundedCornerShape(12.dp)
            ) {
                Column(modifier = Modifier.padding(14.dp)) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text(item.fileName, fontWeight = FontWeight.Bold, maxLines = 1)
                        Text("${(animatedProgress * 100).toInt()}%", fontWeight = FontWeight.Bold)
                    }
                    Spacer(modifier = Modifier.height(6.dp))
                    LinearProgressIndicator(
                        progress = { animatedProgress },
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(8.dp)
                            .clip(RoundedCornerShape(4.dp))
                    )
                }
            }
        }
    }
}

@Composable
private fun NearbyDevicesSection(
    devices: List<com.vishnu.vtransfer.model.Device>,
    onSelectDevice: (com.vishnu.vtransfer.model.Device) -> Unit,
    onConnectIP: () -> Unit
) {
    Column {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text("Nearby macOS Devices (Wi-Fi)", style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            TextButton(onClick = onConnectIP) {
                Text("Direct IP")
            }
        }

        if (devices.isEmpty()) {
            val infiniteTransition = rememberInfiniteTransition(label = "radar")
            val radarScale by infiniteTransition.animateFloat(
                initialValue = 0.9f,
                targetValue = 1.1f,
                animationSpec = infiniteRepeatable(
                    animation = tween(1000, easing = FastOutSlowInEasing),
                    repeatMode = RepeatMode.Reverse
                ),
                label = "scale"
            )

            Card(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 8.dp),
                shape = RoundedCornerShape(16.dp)
            ) {
                Column(
                    modifier = Modifier
                        .padding(20.dp)
                        .fillMaxWidth(),
                    horizontalAlignment = Alignment.CenterHorizontally
                ) {
                    CircularProgressIndicator(
                        modifier = Modifier
                            .size(32.dp)
                            .scale(radarScale),
                        strokeWidth = 3.dp
                    )
                    Spacer(modifier = Modifier.height(10.dp))
                    Text("Searching for local devices on same Wi-Fi…", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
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
private fun SecurityBadge() {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(Icons.Filled.Lock, contentDescription = null, tint = MaterialTheme.colorScheme.onSurface, modifier = Modifier.size(16.dp))
        Spacer(modifier = Modifier.width(6.dp))
        Text("Encrypted between WaveLink 2 apps on your Wi-Fi", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}
