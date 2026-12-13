package ai.pmnotes.farhand.android.ui

import ai.pmnotes.farhand.android.data.Updater
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import kotlinx.coroutines.launch

/** "Farhand x.y.z is available" on the home screen, for the build from the website (data/Updater.kt). */
@Composable
fun UpdateBanner(updater: Updater, modifier: Modifier = Modifier) {
    val scope = rememberCoroutineScope()
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) {
        scope.launch {
            // Back from Settings › Install unknown apps with the switch on: carry on with the update.
            (updater.state as? Updater.State.NeedsPermission)?.let { if (updater.permissionGranted()) updater.install(it.release) }
            updater.check()
            updater.prefetch()
        }
    }
    val s = updater.state
    if (s is Updater.State.Idle) return
    Card(modifier.fillMaxWidth(), colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.secondaryContainer)) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            when (s) {
                is Updater.State.Available -> {
                    Text("Farhand ${s.release.version} is available", style = MaterialTheme.typography.titleMedium)
                    if (updater.canAutoInstall()) Text("It installs itself when you leave Farhand.", style = MaterialTheme.typography.bodyMedium)
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End, verticalAlignment = Alignment.CenterVertically) {
                        Button(onClick = { scope.launch { updater.install(s.release) } }) { Text(if (updater.canAutoInstall()) "Update Now" else "Update") }
                    }
                }
                is Updater.State.Downloading -> {
                    Text("Downloading Farhand ${s.release.version}…", style = MaterialTheme.typography.titleMedium)
                    LinearProgressIndicator(progress = { if (s.release.bytes > 0) s.done.toFloat() / s.release.bytes else 0f }, modifier = Modifier.fillMaxWidth())
                }
                is Updater.State.NeedsPermission -> {
                    Text("Allow Farhand to install its updates", style = MaterialTheme.typography.titleMedium)
                    Text("Android asks once. Turn on \"Allow from this source\", then come back.", style = MaterialTheme.typography.bodyMedium)
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                        Button(onClick = { updater.openPermissionSettings() }) { Text("Open Settings") }
                    }
                }
                Updater.State.Installing -> Text("Installing… Confirm in the window Android shows.", style = MaterialTheme.typography.titleMedium)
                is Updater.State.Failed -> {
                    Text("Couldn't update", style = MaterialTheme.typography.titleMedium)
                    Text(s.message, style = MaterialTheme.typography.bodyMedium)
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                        TextButton(onClick = { scope.launch { updater.install(s.release) } }) { Text("Try Again") }
                    }
                }
                Updater.State.Idle -> Unit
            }
        }
    }
}
