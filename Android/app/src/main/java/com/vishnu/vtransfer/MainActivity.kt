package com.vishnu.vtransfer

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Surface
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.core.content.ContextCompat
import com.vishnu.vtransfer.ui.screens.HomeScreen
import com.vishnu.vtransfer.ui.screens.SettingsScreen
import com.vishnu.vtransfer.ui.theme.WavelinkTheme

private enum class Screen { HOME, SETTINGS }

class MainActivity : ComponentActivity() {

    private val requestPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { _ -> }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                requestPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
            }
        }

        com.vishnu.vtransfer.ui.theme.ThemeChoice.load(this)
        setContent {
            WavelinkTheme {
                Surface(modifier = Modifier.fillMaxSize()) {
                    var screen by remember { mutableStateOf(Screen.HOME) }
                    when (screen) {
                        Screen.HOME -> HomeScreen(onOpenSettings = { screen = Screen.SETTINGS })
                        Screen.SETTINGS -> SettingsScreen(onBack = { screen = Screen.HOME })
                    }
                    val vm: com.vishnu.vtransfer.state.AppViewModel = androidx.lifecycle.viewmodel.compose.viewModel()
                    val prompt by vm.v2.prompt.collectAsState()
                    val notice by vm.v2.notice.collectAsState()
                    com.vishnu.vtransfer.ui.components.V2Dialogs(prompt, notice, vm.v2::dismissPrompt, vm.v2::clearNotice)
                }
            }
        }
    }
}
