package com.vishnu.vtransfer.ui.components

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.vishnu.vtransfer.v2.android.V2Prompt

/** Pairing, verification-code and accept prompts for protocol v2, plus one-line notices. */
@Composable
fun V2Dialogs(prompt: V2Prompt?, notice: String?, onDismissPrompt: () -> Unit, onDismissNotice: () -> Unit) {
    when (prompt) {
        is V2Prompt.ShowPin -> AlertDialog(
            onDismissRequest = onDismissPrompt,
            title = { Text("Pair with WaveLink") },
            text = {
                Column {
                    Text("On the other device, type this PIN:")
                    Spacer(Modifier.height(8.dp))
                    Text(prompt.pin.chunked(3).joinToString(" "), fontSize = 32.sp, style = MaterialTheme.typography.headlineLarge)
                    Spacer(Modifier.height(8.dp))
                    Text("Then check that both screens show the same verification code.", style = MaterialTheme.typography.bodySmall)
                }
            },
            confirmButton = { TextButton(onClick = onDismissPrompt) { Text("Close") } }
        )
        is V2Prompt.ConfirmCode -> AlertDialog(
            onDismissRequest = { prompt.answer.complete(false) },
            title = { Text("Do the codes match?") },
            text = {
                Column {
                    Text("Check that ${prompt.peerName} shows this same code:")
                    Spacer(Modifier.height(8.dp))
                    Text(prompt.code, fontSize = 32.sp, style = MaterialTheme.typography.headlineLarge)
                    Spacer(Modifier.height(8.dp))
                    Text("If the codes differ, someone else may be on the network. Tap \"No\".", style = MaterialTheme.typography.bodySmall)
                }
            },
            confirmButton = { Button(onClick = { prompt.answer.complete(true) }) { Text("Codes match") } },
            dismissButton = { TextButton(onClick = { prompt.answer.complete(false) }) { Text("No") } }
        )
        is V2Prompt.EnterPin -> {
            var pin by remember(prompt) { mutableStateOf("") }
            AlertDialog(
                onDismissRequest = { prompt.answer.complete(null) },
                title = { Text("Pair with ${prompt.peerName}") },
                text = {
                    Column {
                        Text("Open WaveLink on ${prompt.peerName}, choose \"Pair a device\", and type the PIN it shows.")
                        Spacer(Modifier.height(8.dp))
                        OutlinedTextField(
                            value = pin,
                            onValueChange = { v -> pin = v.filter { it.isDigit() }.take(6) },
                            label = { Text("6-digit PIN") },
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword),
                            singleLine = true
                        )
                    }
                },
                confirmButton = { Button(onClick = { prompt.answer.complete(pin) }, enabled = pin.length == 6) { Text("Pair") } },
                dismissButton = { TextButton(onClick = { prompt.answer.complete(null) }) { Text("Cancel") } }
            )
        }
        is V2Prompt.AcceptOffer -> AlertDialog(
            onDismissRequest = { prompt.answer.complete(false) },
            title = { Text("Receive from ${prompt.peerName}?") },
            text = {
                Text(
                    "%d file(s), %.2f GB. Free space here: %.1f GB. Keep WaveLink open until it finishes."
                        .format(java.util.Locale.US, prompt.files, prompt.totalBytes / 1e9, prompt.freeBytes / 1e9)
                )
            },
            confirmButton = { Button(onClick = { prompt.answer.complete(true) }) { Text("Accept") } },
            dismissButton = { TextButton(onClick = { prompt.answer.complete(false) }) { Text("Decline") } }
        )
        is V2Prompt.ApproveBrowser -> AlertDialog(
            onDismissRequest = { prompt.answer.complete(false) },
            title = { Text("Let a browser connect?") },
            text = {
                Text("A ${prompt.what} scanned your WaveLink code and wants to see the files you shared and send files here. Only allow it if that is you or someone you trust.")
            },
            confirmButton = { Button(onClick = { prompt.answer.complete(true) }) { Text("Allow") } },
            dismissButton = { TextButton(onClick = { prompt.answer.complete(false) }) { Text("Don't allow") } }
        )
        null -> {}
    }
    if (prompt == null && notice != null) {
        AlertDialog(
            onDismissRequest = onDismissNotice,
            title = { Text("WaveLink") },
            text = { Text(notice) },
            confirmButton = { TextButton(onClick = onDismissNotice) { Text("OK") } }
        )
    }
}
