package ai.pmnotes.farhand.android.ui

import ai.pmnotes.farhand.android.BuildConfig
import ai.pmnotes.farhand.android.farhand
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import kotlinx.coroutines.launch
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsScreen(onBack: () -> Unit) {
    val ctx = LocalContext.current
    val fh = ctx.farhand
    val s = fh.settings
    var editingName by remember { mutableStateOf(false) }

    Scaffold(topBar = {
        TopAppBar(title = { Text("Settings") },
            navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") } })
    }) { padding ->
        // A readable column on tablets and unfolded phones, centred.
        Box(Modifier.padding(padding).fillMaxSize(), contentAlignment = Alignment.TopCenter) {
        Column(Modifier.widthIn(max = 640.dp).fillMaxSize().verticalScroll(rememberScrollState())) {
            Section("This device")
            ListItem(headlineContent = { Text("Name") }, supportingContent = { Text(s.effectiveDeviceName()) },
                modifier = Modifier.clickable { editingName = true })
            ListItem(headlineContent = { Text("Device ID") }, supportingContent = { Text(fingerprint(fh.identity.deviceId)) })

            Section("Controlling")
            Toggle("Touch moves the pointer directly", "Off: the screen works like a trackpad.", s.directTouch, s::updateDirectTouch)
            Toggle("Ctrl as ⌘", "On a hardware keyboard, Ctrl shortcuts become ⌘ shortcuts on the Mac.", s.ctrlAsCommand, s::updateCtrlAsCommand)
            Toggle("Share clipboard", "Text copied on the Mac comes to this device.", s.shareClipboard, s::updateShareClipboard)
            Toggle("Keep screen on", "During a session.", s.keepScreenOn, s::updateKeepScreenOn)

            Section("Network")
            Toggle("Always relay", "Send everything through Farhand's relay server instead of directly. Slower, hides your address from the Mac's network.",
                s.alwaysRelay, s::updateAlwaysRelay)
            Toggle("Use HEVC video", "Experimental. Sharper text at the same speed when the Mac supports it; light colours may look too bright on some phones.",
                s.useHevc, s::updateUseHevc)

            Section("Privacy")
            val act = ctx as androidx.fragment.app.FragmentActivity
            val canGate = ConnectGate.available(act)
            ToggleRow("Require unlock to connect",
                if (canGate || s.requireBiometric) "Ask for your fingerprint, face or screen lock before connecting."
                else "Set a screen lock or fingerprint in Android Settings to use this.",
                s.requireBiometric, canGate || s.requireBiometric, s::updateRequireBiometric)
            Toggle("Mac previews", "Show a blurred picture of each Mac's screen from your last session on its card.", s.showPreviews) { on ->
                s.updateShowPreviews(on)
                if (!on) fh.snapshots.removeAll()
            }
            Toggle("Share usage data", "Anonymous usage and diagnostics data to improve quality. Never what's on the screen or what you type.",
                s.usageData) { on -> fh.setUsageData(on) }
            ListItem(headlineContent = { Text("Privacy Policy") }, modifier = Modifier.clickable {
                ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://farhand.pmnotes.ai/privacy/")))
            })
            ListItem(headlineContent = { Text("Help and Support") }, modifier = Modifier.clickable {
                ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://farhand.pmnotes.ai/support/")))
            })
            HorizontalDivider()
            ListItem(headlineContent = { Text("Version") }, supportingContent = { Text(BuildConfig.VERSION_NAME + if (BuildConfig.DEBUG) " (debug)" else "") })
            if (fh.updater.enabled) {
                val scope = rememberCoroutineScope()
                var checked by remember { mutableStateOf<Boolean?>(null) }
                val st = fh.updater.state
                ListItem(headlineContent = { Text("Check for Updates") },
                    supportingContent = {
                        Text(when {
                            checked == false -> "Couldn't reach farhand.pmnotes.ai. Check your connection."
                            st is ai.pmnotes.farhand.android.data.Updater.State.Idle && checked == true -> "Farhand is up to date."
                            st is ai.pmnotes.farhand.android.data.Updater.State.Idle -> "Farhand checks once a day and offers updates on the home screen."
                            else -> "An update is waiting on the home screen."
                        })
                    },
                    modifier = Modifier.clickable { scope.launch { checked = fh.updater.check(force = true) } })
            }
        }
        }
    }

    if (editingName) {
        var name by remember { mutableStateOf(s.deviceName) }
        AlertDialog(
            onDismissRequest = { editingName = false },
            title = { Text("Device name") },
            text = {
                Column {
                    Text("Macs show this name for this device.")
                    OutlinedTextField(name, { name = it.take(40) }, singleLine = true, placeholder = { Text(android.os.Build.MODEL ?: "Android") })
                }
            },
            confirmButton = { TextButton(onClick = { s.updateDeviceName(name.trim()); editingName = false }) { Text("Save") } },
            dismissButton = { TextButton(onClick = { editingName = false }) { Text("Cancel") } },
        )
    }
}

@Composable
private fun Section(title: String) {
    Text(title, style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary,
        modifier = Modifier.padding(start = 16.dp, top = 24.dp, bottom = 4.dp))
}

@Composable
private fun Toggle(title: String, detail: String, value: Boolean, set: (Boolean) -> Unit) = ToggleRow(title, detail, value, true, set)

@Composable
private fun ToggleRow(title: String, detail: String, value: Boolean, enabled: Boolean, set: (Boolean) -> Unit) {
    ListItem(
        headlineContent = { Text(title) },
        supportingContent = { Text(detail) },
        trailingContent = { Switch(checked = value, onCheckedChange = set, enabled = enabled) },
        modifier = Modifier.clickable(enabled = enabled) { set(!value) },
    )
}
