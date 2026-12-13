package ai.pmnotes.farhand.android.ui

import ai.pmnotes.farhand.android.farhand
import ai.pmnotes.farhand.core.RemoteHost
import ai.pmnotes.farhand.core.TrustedHost
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Computer
import androidx.compose.material.icons.filled.DesktopMac
import androidx.compose.material.icons.filled.LaptopMac
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.QrCodeScanner
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Terminal
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LargeTopAppBar
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.foundation.Image
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import kotlinx.coroutines.launch

/** What the card shows for a Mac, guessed from its name like `MacKind` on the Mac. */
private fun macIcon(name: String): ImageVector {
    val n = name.lowercase()
    return when {
        "book" in n || "laptop" in n -> Icons.Filled.LaptopMac
        "imac" in n || "studio" in n || "mini" in n || "pro" in n -> Icons.Filled.DesktopMac
        else -> Icons.Filled.Computer
    }
}

private fun lastSeen(ms: Long): String {
    if (ms <= 0) return "Offline"
    val mins = (System.currentTimeMillis() - ms) / 60_000
    return when {
        mins < 60 -> "Offline · seen within the hour"
        mins < 24 * 60 -> "Offline · seen ${mins / 60} h ago"
        else -> "Offline · seen ${mins / (24 * 60)} d ago"
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HomeScreen(onConnect: (String) -> Unit, onTerminal: (String) -> Unit, onPair: () -> Unit, onSettings: () -> Unit) {
    val ctx = LocalContext.current
    val fh = ctx.farhand
    val scope = rememberCoroutineScope()
    val snackbar = remember { SnackbarHostState() }
    var macs by remember { mutableStateOf(fh.trust.all()) }
    var online by remember { mutableStateOf<Map<String, RemoteHost>?>(null) }
    /** Macs whose server couldn't be asked on the last refresh. */
    var unchecked by remember { mutableStateOf(emptySet<String>()) }
    var previews by remember { mutableStateOf(0) }
    var refreshing by remember { mutableStateOf(false) }
    var forgetting by remember { mutableStateOf<TrustedHost?>(null) }
    var renaming by remember { mutableStateOf<TrustedHost?>(null) }

    suspend fun refresh() {
        refreshing = true
        macs = fh.trust.all()
        fh.snapshots.prune(macs.map { it.deviceId }.toSet())
        previews++
        // Each Mac's own server (the official one, or a Debug build's dev server).
        val found = HashMap<String, RemoteHost>()
        val failed = HashSet<String>()
        for ((base, group) in macs.groupBy { it.apiBase }) {
            try {
                fh.api(base).hosts().forEach { found[it.deviceId] = it }
            } catch (_: Exception) {
                failed += group.map { it.deviceId }
            }
        }
        online = found
        unchecked = failed
        if (failed.isNotEmpty()) snackbar.showSnackbar("Couldn't reach the Farhand service. Check your connection.")
        refreshing = false
    }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { scope.launch { refresh() } }

    fun open(id: String, terminal: Boolean) {
        val go = { if (terminal) onTerminal(id) else onConnect(id) }
        if (fh.settings.requireBiometric) {
            ConnectGate.authenticate(ctx as FragmentActivity, "Connect to ${displayName(fh, id)}") { ok -> if (ok) go() }
        } else go()
    }

    val scroll = TopAppBarDefaults.exitUntilCollapsedScrollBehavior()
    Scaffold(
        modifier = Modifier.nestedScroll(scroll.nestedScrollConnection),
        topBar = {
            LargeTopAppBar(
                title = { Text("Your Macs") },
                actions = { IconButton(onClick = onSettings) { Icon(Icons.Filled.Settings, contentDescription = "Settings") } },
                scrollBehavior = scroll,
            )
        },
        floatingActionButton = {
            if (macs.isNotEmpty()) ExtendedFloatingActionButton(onClick = onPair, icon = { Icon(Icons.Filled.Add, null) }, text = { Text("Add Mac") })
        },
        snackbarHost = { SnackbarHost(snackbar) },
    ) { padding ->
        PullToRefreshBox(isRefreshing = refreshing, onRefresh = { scope.launch { refresh() } }, modifier = Modifier.padding(padding).fillMaxSize()) {
          Column(Modifier.fillMaxSize()) {
            if (fh.updater.enabled) UpdateBanner(fh.updater, Modifier.padding(horizontal = 16.dp, vertical = 8.dp))
            if (macs.isEmpty()) {
                EmptyState(onPair)
            } else {
                val sorted = macs.sortedByDescending { fh.settings.lastUsed(it.deviceId) }
                LazyVerticalGrid(
                    columns = GridCells.Adaptive(minSize = 280.dp),
                    contentPadding = PaddingValues(16.dp, 8.dp, 16.dp, 96.dp),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                    modifier = Modifier.fillMaxSize(),
                ) {
                    items(sorted, key = { it.deviceId }) { mac ->
                        val remote = online?.get(mac.deviceId)
                        val unknown = mac.deviceId in unchecked
                        val preview = remember(mac.deviceId, previews, fh.snapshotsVersion, fh.settings.showPreviews) {
                            if (fh.settings.showPreviews) fh.snapshots.load(mac.deviceId)?.asImageBitmap() else null
                        }
                        MacCard(
                            name = displayName(fh, mac.deviceId),
                            preview = preview,
                            status = when {
                                unknown -> "Couldn't check"
                                online == null -> "Checking…"
                                remote == null -> "No longer paired"
                                remote.online -> "Online"
                                else -> lastSeen(remote.lastSeenMs)
                            },
                            isOnline = remote?.online == true,
                            unpaired = online != null && remote == null && !unknown,
                            onOpen = { open(mac.deviceId, terminal = false) },
                            onTerminal = { open(mac.deviceId, terminal = true) },
                            onRename = { renaming = mac },
                            onForget = { forgetting = mac },
                        )
                    }
                }
            }
          }
        }
    }

    forgetting?.let { mac ->
        AlertDialog(
            onDismissRequest = { forgetting = null },
            title = { Text("Forget ${displayName(fh, mac.deviceId)}?") },
            text = { Text("This device won't be able to connect to that Mac until you pair again from the Mac.") },
            confirmButton = {
                TextButton(onClick = {
                    forgetting = null
                    scope.launch {
                        runCatching { fh.api(mac.apiBase).removeHost(mac.deviceId) }
                        fh.trust.remove(mac.deviceId)
                        fh.settings.forgetMac(mac.deviceId)
                        fh.snapshots.remove(mac.deviceId)
                        ai.pmnotes.farhand.android.data.SavedMacPasswords(ctx).forget(mac.deviceId)
                        macs = fh.trust.all()
                    }
                }) { Text("Forget", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = { TextButton(onClick = { forgetting = null }) { Text("Cancel") } },
        )
    }

    renaming?.let { mac ->
        MacSettingsSheet(fh, mac.deviceId, onDismiss = { renaming = null; macs = fh.trust.all() },
            onForget = { renaming = null; forgetting = mac })
    }
}

fun displayName(fh: ai.pmnotes.farhand.android.FarhandApp, id: String): String =
    fh.settings.macName(id)?.takeIf { it.isNotBlank() } ?: fh.trust.host(id)?.name ?: "Mac"

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun MacCard(
    name: String, preview: ImageBitmap?, status: String, isOnline: Boolean, unpaired: Boolean,
    onOpen: () -> Unit, onTerminal: () -> Unit, onRename: () -> Unit, onForget: () -> Unit,
) {
    var menu by remember { mutableStateOf(false) }
    Card(
        modifier = Modifier.fillMaxWidth().clip(CardDefaults.shape).combinedClickable(onClick = onOpen, onLongClick = { menu = true }),
        colors = CardDefaults.elevatedCardColors(),
        elevation = CardDefaults.elevatedCardElevation(),
    ) {
        Box(Modifier.fillMaxWidth().aspectRatio(16f / 9f), contentAlignment = Alignment.Center) {
            Surface(color = MaterialTheme.colorScheme.surfaceContainerHighest, modifier = Modifier.fillMaxSize()) {}
            if (preview != null) {
                Image(preview, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
            } else {
                Icon(macIcon(name), contentDescription = null, modifier = Modifier.size(64.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        Row(Modifier.padding(start = 16.dp, end = 4.dp, top = 8.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(name, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.size(8.dp).clip(CircleShape).let {
                        it.then(Modifier) }) {
                        Surface(color = when { unpaired -> MaterialTheme.colorScheme.error; isOnline -> Color(0xFF2E9E5B); else -> MaterialTheme.colorScheme.outline },
                            modifier = Modifier.fillMaxSize()) {}
                    }
                    Spacer(Modifier.width(6.dp))
                    Text(status, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            Box {
                IconButton(onClick = { menu = true }) { Icon(Icons.Filled.MoreVert, contentDescription = "More for $name") }
                DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                    DropdownMenuItem(text = { Text("Connect") }, onClick = { menu = false; onOpen() })
                    DropdownMenuItem(text = { Text("Open Terminal") }, leadingIcon = { Icon(Icons.Filled.Terminal, null) }, onClick = { menu = false; onTerminal() })
                    DropdownMenuItem(text = { Text("Edit…") }, onClick = { menu = false; onRename() })
                    DropdownMenuItem(text = { Text("Forget…", color = MaterialTheme.colorScheme.error) }, onClick = { menu = false; onForget() })
                }
            }
        }
    }
}

@Composable
private fun EmptyState(onPair: () -> Unit) {
    Column(Modifier.fillMaxSize().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
        Icon(Icons.Filled.DesktopMac, null, Modifier.size(96.dp), tint = MaterialTheme.colorScheme.primary)
        Spacer(Modifier.height(24.dp))
        Text("Control your Mac from here", style = MaterialTheme.typography.headlineSmall, textAlign = TextAlign.Center)
        Spacer(Modifier.height(8.dp))
        Text(
            "Install Farhand on your Mac from farhand.pmnotes.ai, choose Pair New Device… in its menu, then scan the code it shows.",
            style = MaterialTheme.typography.bodyLarge, textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Spacer(Modifier.height(24.dp))
        androidx.compose.material3.Button(onClick = onPair) {
            Icon(Icons.Filled.QrCodeScanner, null); Spacer(Modifier.width(8.dp)); Text("Pair a Mac")
        }
        Spacer(Modifier.height(32.dp))
        // First-run notice for usage data, with the privacy link (as on the iPhone).
        val ctx = LocalContext.current
        Text("Farhand shares anonymous usage and diagnostics data to improve quality. Change this in Settings.",
            style = MaterialTheme.typography.bodySmall, textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.onSurfaceVariant)
        TextButton(onClick = {
            ctx.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW, android.net.Uri.parse("https://farhand.pmnotes.ai/privacy/")))
        }) { Text("Privacy") }
    }
}
