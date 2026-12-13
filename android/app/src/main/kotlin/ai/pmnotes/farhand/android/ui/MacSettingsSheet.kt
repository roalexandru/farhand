package ai.pmnotes.farhand.android.ui

import ai.pmnotes.farhand.android.FarhandApp
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.material3.RadioButton
import androidx.compose.ui.semantics.Role
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp

/** Edit… for one Mac (the iPhone's MacSettingsSheet): kept on this device only, cleared by Forget. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MacSettingsSheet(fh: FarhandApp, hostId: String, onDismiss: () -> Unit, onForget: () -> Unit) {
    val s = fh.settings
    var name by remember { mutableStateOf(displayName(fh, hostId)) }
    var quality by remember { mutableIntStateOf(s.macQuality(hostId)) }
    var after by remember { mutableIntStateOf(s.macAfterSession(hostId)) }
    var privacy by remember { mutableIntStateOf(s.macPrivacy(hostId)) }

    fun save() {
        s.setMacName(hostId, name.trim())
        s.setMacQuality(hostId, quality)
        s.setMacAfterSession(hostId, after)
        s.setMacPrivacy(hostId, privacy)
        onDismiss()
    }
    // Opens fully, with Save in its header, so it's never below the fold.
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = androidx.compose.material3.rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
            TextButton(onClick = onDismiss) { Text("Cancel") }
            Text("Edit Mac", style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f),
                textAlign = androidx.compose.ui.text.style.TextAlign.Center)
            Button(onClick = { save() }) { Text("Save") }
        }
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 24.dp).navigationBarsPadding().imePadding()) {
            Spacer(Modifier.height(8.dp))
            OutlinedTextField(name, { name = it.take(40) }, label = { Text("Name on this device") }, singleLine = true, modifier = Modifier.fillMaxWidth())

            Choice("Start sessions at", listOf("Auto", "High", "Balanced", "Low"), quality) { quality = it }
            // AfterSession: RESTORE 0, LOCK 1, LOCK_DISPLAY_OFF 2, LEAVE 3.
            // Four longer answers: a radio list (Material's pattern), so none is cut off on a phone.
            RadioChoice("After a session, the Mac", listOf("Goes back as it was", "Locks", "Locks and turns its screen off", "Stays unlocked"), after) { after = it }
            Text("A Mac whose owner doesn't allow \"Stays\" puts itself back as it was.", style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
            Choice("Mac's own screen during a session", listOf("Visible", "Frosted", "Hidden"), privacy) { privacy = it }

            Spacer(Modifier.height(24.dp))
            TextButton(onClick = onForget) { Text("Forget This Mac…", color = MaterialTheme.colorScheme.error) }
            Spacer(Modifier.height(16.dp))
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun Choice(title: String, labels: List<String>, selected: Int, onSelect: (Int) -> Unit) {
    Spacer(Modifier.height(20.dp))
    Text(title, style = MaterialTheme.typography.titleSmall)
    Spacer(Modifier.height(8.dp))
    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
        labels.forEachIndexed { i, l ->
            SegmentedButton(selected = selected == i, onClick = { onSelect(i) }, shape = SegmentedButtonDefaults.itemShape(i, labels.size)) {
                Text(l, maxLines = 1, style = MaterialTheme.typography.labelSmall)
            }
        }
    }
}

@Composable
private fun RadioChoice(title: String, labels: List<String>, selected: Int, onSelect: (Int) -> Unit) {
    Spacer(Modifier.height(20.dp))
    Text(title, style = MaterialTheme.typography.titleSmall)
    Column(Modifier.selectableGroup()) {
        labels.forEachIndexed { i, l ->
            Row(Modifier.fillMaxWidth().heightIn(min = 48.dp)
                .selectable(selected = selected == i, role = Role.RadioButton, onClick = { onSelect(i) }),
                verticalAlignment = Alignment.CenterVertically) {
                RadioButton(selected = selected == i, onClick = null)
                Spacer(Modifier.width(12.dp))
                Text(l, style = MaterialTheme.typography.bodyLarge)
            }
        }
    }
}
