package com.vishnu.vtransfer.ui.screens

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.ui.graphics.asImageBitmap
import com.vishnu.vtransfer.security.QRCodeGenerator
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewmodel.compose.viewModel
import com.vishnu.vtransfer.state.AppViewModel

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsScreen(
    viewModel: AppViewModel = viewModel(),
    onBack: () -> Unit = {}
) {
    val uiState by viewModel.uiState.collectAsState()
    val speed by viewModel.speedTest.collectAsState()
    var selectedHost by remember { mutableStateOf<String?>(null) }
    var nameField by remember { mutableStateOf("Android Device") }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Settings") },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                    }
                }
            )
        }
    ) { padding ->
        Column(
            modifier = Modifier
                .padding(padding)
                .padding(16.dp)
                .fillMaxSize()
                .verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            OutlinedTextField(
                value = nameField,
                onValueChange = { nameField = it },
                label = { Text("Device Name") },
                modifier = Modifier.fillMaxWidth()
            )

            Card(
                modifier = Modifier.fillMaxWidth(),
                colors = CardDefaults.cardColors(
                    containerColor = MaterialTheme.colorScheme.surfaceVariant
                )
            ) {
                Column(modifier = Modifier.padding(16.dp)) {
                    Text("Local IP: ${uiState.localIP}", style = MaterialTheme.typography.titleMedium)
                    Spacer(modifier = Modifier.height(4.dp))
                    Text("Other devices on this Wi-Fi find this phone automatically.", style = MaterialTheme.typography.bodySmall)
                }
            }

            // Protocol v2 pairing: show a PIN for another device to type.
            Card(modifier = Modifier.fillMaxWidth()) {
                Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("Pair a device", style = MaterialTheme.typography.titleMedium)
                    Text(
                        "Encrypted transfers need a one-time pairing. Tap below, then type the PIN on the other device and check that both show the same code.",
                        style = MaterialTheme.typography.bodySmall
                    )
                    Button(onClick = { viewModel.v2.showPairingPin() }) { Text("Show pairing PIN") }
                    val trusted = remember(uiState) { viewModel.v2.trustedDevices() }
                    trusted.forEach { d ->
                        Row(verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                            Text(d.deviceName, modifier = Modifier.weight(1f))
                            TextButton(onClick = { viewModel.v2.forget(d.fingerprint) }) { Text("Forget") }
                        }
                    }
                }
            }

            // Browser page: an iPhone (or any browser) scans the QR code to download shared files or send files here.
            // Also on the home screen ("Connect an iPhone").
            Card(modifier = Modifier.fillMaxWidth()) {
                Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("Connect an iPhone or any browser", style = MaterialTheme.typography.titleMedium)
                    com.vishnu.vtransfer.ui.components.IPhoneShareContent(viewModel, uiState.localIP)
                }
            }

            // Speed test mode: generated data, no disk read, 30 seconds.
            Card(modifier = Modifier.fillMaxWidth()) {
                Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("Speed test", style = MaterialTheme.typography.titleMedium)
                    Text(
                        "Sends test data (nothing from your storage) to another WaveLink device for 30 seconds. Keep WaveLink open on both devices.",
                        style = MaterialTheme.typography.bodySmall
                    )
                    val devices = uiState.nearbyDevices.filter { it.host != null }
                    if (devices.isEmpty()) {
                        Text("No devices found yet.", style = MaterialTheme.typography.bodySmall)
                    }
                    devices.forEach { device ->
                        Row(verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                            RadioButton(
                                selected = selectedHost == device.host,
                                onClick = { selectedHost = device.host },
                                enabled = !speed.running
                            )
                            Text(device.name)
                        }
                    }
                    Button(
                        onClick = { selectedHost?.let { viewModel.runSpeedTest(it) } },
                        enabled = !speed.running && selectedHost != null
                    ) {
                        Text(if (speed.running) "Testing…" else "Run 30-second test")
                    }
                    if (speed.liveLine.isNotEmpty()) Text(speed.liveLine, style = MaterialTheme.typography.bodySmall)
                    speed.resultLines.forEach { Text(it, style = MaterialTheme.typography.bodyMedium) }
                    speed.error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                    speed.lastReceivedLine?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
                }
            }
        }
    }
}
