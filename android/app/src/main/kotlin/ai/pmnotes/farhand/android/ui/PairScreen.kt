package ai.pmnotes.farhand.android.ui

import ai.pmnotes.farhand.android.AppVersion
import ai.pmnotes.farhand.android.BuildConfig
import ai.pmnotes.farhand.android.farhand
import ai.pmnotes.farhand.core.ClientPairing
import ai.pmnotes.farhand.core.PairingException
import ai.pmnotes.farhand.core.PairingInvite
import ai.pmnotes.farhand.core.PairingPhase
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.ContentPaste
import androidx.compose.material.icons.filled.ErrorOutline
import androidx.compose.material.icons.filled.QrCodeScanner
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedCard
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.activity.compose.rememberLauncherForActivityResult
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions

/** Device IDs are shown one way everywhere: 16 uppercase hex digits in groups of four. */
fun fingerprint(deviceId: String): String = deviceId.take(16).uppercase().chunked(4).joinToString(" ")

private sealed class Step {
    object Entry : Step()
    data class Confirm(val invite: PairingInvite) : Step()
    data class Running(val invite: PairingInvite) : Step()
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PairScreen(initialLink: String?, onDone: () -> Unit) {
    val ctx = LocalContext.current
    val fh = ctx.farhand
    val clipboard = LocalClipboardManager.current
    var error by remember { mutableStateOf<String?>(null) }
    var step by remember {
        mutableStateOf<Step>(initialLink?.let { runCatching { Step.Confirm(PairingInvite.parse(it)) }.getOrNull() } ?: Step.Entry)
    }
    var phase by remember { mutableStateOf<PairingPhase>(PairingPhase.Idle) }
    var pairing by remember { mutableStateOf<ClientPairing?>(null) }
    DisposableEffect(Unit) { onDispose { if (pairing?.phase !is PairingPhase.Paired) pairing?.cancel() } }

    fun accept(link: String) {
        try {
            step = Step.Confirm(PairingInvite.parse(link)); error = null
        } catch (e: PairingException) {
            error = if (e.code == "unsupported_version") "This link is from a newer Farhand. Update this app and try again."
            else "That isn't a Farhand pairing link. On the Mac, choose Pair New Device… and scan the code it shows."
        }
    }

    val scanner = rememberLauncherForActivityResult(ScanContract()) { result -> result.contents?.let(::accept) }
    fun scan() {
        scanner.launch(ScanOptions().setDesiredBarcodeFormats(ScanOptions.QR_CODE).setPrompt("Scan the code on your Mac")
            .setBeepEnabled(false).setOrientationLocked(false))
    }

    fun start(invite: PairingInvite) {
        step = Step.Running(invite)
        val p = ClientPairing(invite, fh.identity, fh.trust, fh.api(invite.apiBase), fh.settings.effectiveDeviceName(),
            AppVersion.reported, onPhase = { phase = it },
            allowDevServer = BuildConfig.DEBUG)
        pairing = p
        p.start()
    }

    Scaffold(topBar = {
        TopAppBar(
            title = { Text("Add a Mac") },
            navigationIcon = { IconButton(onClick = onDone) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back") } },
        )
    }) { padding ->
        // A readable column on tablets and unfolded phones, centred.
        Box(Modifier.padding(padding).fillMaxSize(), contentAlignment = Alignment.TopCenter) {
        Column(
            Modifier.widthIn(max = 480.dp).fillMaxSize().verticalScroll(rememberScrollState()).padding(24.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            when (val s = step) {
                Step.Entry -> {
                    Text("On your Mac, open Farhand in the menu bar and choose Pair New Device…. Then scan the code it shows.",
                        style = MaterialTheme.typography.bodyLarge, textAlign = TextAlign.Center)
                    Button(onClick = ::scan, modifier = Modifier.fillMaxWidth()) {
                        Icon(Icons.Filled.QrCodeScanner, null); Spacer(Modifier.width(8.dp)); Text("Scan Code")
                    }
                    OutlinedButton(onClick = { clipboard.getText()?.text?.let(::accept) ?: run { error = "The clipboard is empty." } }, modifier = Modifier.fillMaxWidth()) {
                        Icon(Icons.Filled.ContentPaste, null); Spacer(Modifier.width(8.dp)); Text("Paste Link")
                    }
                    Text("On the Mac, Copy Link puts the pairing link on the clipboard.", style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
                }
                is Step.Confirm -> {
                    Text("Pair with this Mac?", style = MaterialTheme.typography.headlineSmall)
                    OutlinedCard(Modifier.fillMaxWidth()) {
                        Column(Modifier.padding(16.dp)) {
                            Text(s.invite.hostName, style = MaterialTheme.typography.titleLarge)
                            Spacer(Modifier.height(4.dp))
                            Text("ID ${fingerprint(s.invite.hostDeviceId)}", fontFamily = FontFamily.Monospace,
                                color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                    Text("Check that the name and ID match what the Mac's pairing window shows.", textAlign = TextAlign.Center,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Button(onClick = { start(s.invite) }, modifier = Modifier.fillMaxWidth()) { Text("Continue") }
                    OutlinedButton(onClick = { step = Step.Entry }, modifier = Modifier.fillMaxWidth()) { Text("Use Another Code") }
                }
                is Step.Running -> RunningPairing(s.invite, phase, onDone = onDone, onRetry = { pairing?.cancel(); step = Step.Entry; phase = PairingPhase.Idle })
            }
            error?.let { Text(it, color = MaterialTheme.colorScheme.error, textAlign = TextAlign.Center) }
        }
        }
    }
}

@Composable
private fun RunningPairing(invite: PairingInvite, phase: PairingPhase, onDone: () -> Unit, onRetry: () -> Unit) {
    when (phase) {
        is PairingPhase.ShowCode -> {
            Text("Type this code on ${invite.hostName}", style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center)
            val spaced = phase.code.chunked(3).joinToString(" ")
            Text(spaced, fontSize = 56.sp, fontWeight = FontWeight.SemiBold, fontFamily = FontFamily.Monospace,
                modifier = Modifier.semantics { contentDescription = "Code " + phase.code.toList().joinToString(" ") })
            Text("The Mac checks it and finishes pairing.", color = MaterialTheme.colorScheme.onSurfaceVariant)
            CircularProgressIndicator(Modifier.size(24.dp))
        }
        is PairingPhase.Paired -> {
            Icon(Icons.Filled.CheckCircle, null, Modifier.size(72.dp), tint = MaterialTheme.colorScheme.primary)
            Text("Paired with ${phase.host.name}", style = MaterialTheme.typography.headlineSmall, textAlign = TextAlign.Center)
            Button(onClick = onDone, modifier = Modifier.fillMaxWidth()) { Text("Done") }
        }
        PairingPhase.Rejected, is PairingPhase.Failed -> {
            Icon(Icons.Filled.ErrorOutline, null, Modifier.size(72.dp), tint = MaterialTheme.colorScheme.error)
            Text(if (phase is PairingPhase.Failed) phase.message else "The Mac declined the pairing.", textAlign = TextAlign.Center)
            FilledTonalButton(onClick = onRetry, modifier = Modifier.fillMaxWidth()) { Text("Try Again") }
        }
        else -> {
            CircularProgressIndicator()
            Text(if (phase == PairingPhase.WaitingForHost) "Waiting for ${invite.hostName}…" else "Connecting…")
        }
    }
}
