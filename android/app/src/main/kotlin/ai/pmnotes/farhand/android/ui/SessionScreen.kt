package ai.pmnotes.farhand.android.ui

import ai.pmnotes.farhand.android.farhand
import ai.pmnotes.farhand.android.rtc.WebRtc
import ai.pmnotes.farhand.android.session.KeyMap
import ai.pmnotes.farhand.android.session.SessionModel
import ai.pmnotes.farhand.core.ClientPhase
import ai.pmnotes.farhand.core.HID
import ai.pmnotes.farhand.core.FloatingPlacement
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.unit.IntSize
import ai.pmnotes.farhand.core.TouchAction
import ai.pmnotes.farhand.core.TouchInterpreter
import ai.pmnotes.farhand.core.TouchMode
import android.app.Activity
import android.view.WindowManager
import androidx.activity.compose.BackHandler
import ai.pmnotes.farhand.android.data.SavedMacPasswords
import androidx.compose.material3.Checkbox
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.foundation.selection.toggleable
import androidx.fragment.app.FragmentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.UploadFile
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.ContentPaste
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.Keyboard
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Mouse
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material.icons.filled.TouchApp
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.AssistChip
import androidx.compose.material3.AssistChipDefaults
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.nativeKeyCode
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.viewmodel.compose.viewModel
import farhand.v1.Datachannel as D
import farhand.v1.Peer
import kotlinx.coroutines.delay
import ai.pmnotes.farhand.android.rtc.VideoTextureView
import ai.pmnotes.farhand.android.session.KeyboardSinkView
import ai.pmnotes.farhand.android.session.MacTypingTarget
import ai.pmnotes.farhand.core.FRect
import ai.pmnotes.farhand.core.ZoomView
import androidx.compose.foundation.layout.offset
import androidx.compose.ui.unit.IntOffset
import androidx.core.view.WindowCompat
import kotlin.math.roundToInt

@Composable
fun SessionScreen(hostId: String, onClose: () -> Unit) {
    val ctx = LocalContext.current
    val fh = ctx.farhand
    val model: SessionModel = viewModel()
    LaunchedEffect(hostId) { model.start(hostId, terminalOnly = false) }

    // Keep the screen on and the session full-screen and dark, whatever the system theme: light status bar icons.
    DisposableEffect(Unit) {
        fh.openSessions++
        onDispose { fh.openSessions-- }
    }
    DisposableEffect(Unit) {
        val w = (ctx as Activity).window
        if (fh.settings.keepScreenOn) w.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        SystemBars.enterStage(ctx as Activity)
        onDispose {
            w.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            SystemBars.leaveStage(ctx as Activity)
        }
    }

    val phase = model.phase
    BackHandler { model.end(); onClose() }
    LaunchedEffect(Unit) { fh.feature(if (fh.settings.directTouch) "input_touch" else "input_trackpad") }

    var toolbarOpen by remember { mutableStateOf(true) }
    var keyboard by remember { mutableStateOf(false) }
    var mode by remember { mutableStateOf(if (fh.settings.directTouch) TouchMode.DIRECT else TouchMode.TRACKPAD) }
    var zoom by remember { mutableFloatStateOf(1f) }
    var pan by remember { mutableStateOf(Offset.Zero) }
    var showUnlock by remember { mutableStateOf(false) }
    val saved = remember { SavedMacPasswords(ctx) }
    var pendingSave by remember { mutableStateOf<String?>(null) }
    val activity = ctx as FragmentActivity
    // A ticked password is kept only once the Mac reports it unlocked, so a typo is never saved.
    LaunchedEffect(model.hostStatus.screenLocked) {
        val pw = pendingSave
        if (!model.hostStatus.screenLocked && pw != null) {
            pendingSave = null
            ConnectGate.authenticate(activity, "Save the Mac's password") { ok -> if (ok) saved.save(hostId, pw) }
        }
    }
    // A try that didn't unlock the Mac (typo) must not be kept, or the next real unlock would save it.
    LaunchedEffect(pendingSave) {
        if (pendingSave != null) {
            kotlinx.coroutines.delay(6000)
            if (model.hostStatus.screenLocked) pendingSave = null
        }
    }
    fun unlockTapped() {
        if (saved.has(hostId)) {
            ConnectGate.authenticate(activity, "Unlock ${displayName(fh, hostId)}") { ok ->
                val pw = if (ok) saved.read(hostId) else null
                if (pw == null) showUnlock = true else model.unlock(pw)
            }
        } else showUnlock = true
    }

    val SessionToolbar: @Composable () -> Unit = {
        Toolbar(
            open = toolbarOpen, onToggle = { toolbarOpen = !toolbarOpen }, model = model, mode = mode,
            onMode = { mode = it; fh.settings.updateDirectTouch(it == TouchMode.DIRECT) },
            keyboard = keyboard, onKeyboard = { keyboard = !keyboard; if (keyboard) fh.feature("keyboard_opened") },
            onEnd = { model.end(); onClose() }, onResetZoom = { zoom = 1f; pan = Offset.Zero },
        )
    }

    Box(Modifier.fillMaxSize().background(Stage)) {
        // Clipped: a zoomed picture never runs under the status bar or the keyboard.
        BoxWithConstraints(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing).imePadding().clipToBounds()) {
            val density = LocalDensity.current
            val viewW = with(density) { maxWidth.toPx() }
            val viewH = with(density) { maxHeight.toPx() }
            val d = model.display
            // The remote frame, fitted into the view (letterboxed), then zoomed and panned locally. The picture's own
            // size decides the shape (the display's, until the first frame).
            val fs = model.frameSize
            val aspect = when {
                fs != null && fs.first > 0 && fs.second > 0 -> fs.first.toFloat() / fs.second
                d != null && d.widthPx > 0 && d.heightPx > 0 -> d.widthPx.toFloat() / d.heightPx
                else -> 16f / 10f
            }
            val fitW = minOf(viewW, viewH * aspect)
            val fitH = fitW / aspect
            val ox = (viewW - fitW) / 2; val oy = (viewH - fitH) / 2

            val interpreter = remember { TouchInterpreter({ model.onTouch(it) }) }
            interpreter.mode = mode
            interpreter.remoteWidthPt = (d?.widthPt ?: 1440).toFloat()
            interpreter.remoteHeightPt = (d?.heightPt ?: 900).toFloat()
            interpreter.setGeometry(viewW, viewH, fitW * zoom, fitH * zoom)
            interpreter.toRemote = { x, y ->
                // Undo the local zoom and pan, then the letterbox.
                val cx = viewW / 2; val cy = viewH / 2
                val ux = (x - cx - pan.x) / zoom + cx; val uy = (y - cy - pan.y) / zoom + cy
                ((ux - ox) / fitW).coerceIn(0f, 1f) to ((uy - oy) / fitH).coerceIn(0f, 1f)
            }

            Box(Modifier.fillMaxSize().graphicsLayer {
                scaleX = zoom; scaleY = zoom; translationX = pan.x; translationY = pan.y
            }) {
                VideoLayer(model, ox, oy, fitW, fitH)
            }

            // Zoom detail and telemetry see where the picture is drawn, in screen pixels.
            LaunchedEffect(zoom, pan, viewW, viewH, fitW, fitH, fs) {
                val cx = viewW / 2; val cy = viewH / 2
                val content = FRect(cx + pan.x + (ox - cx) * zoom, cy + pan.y + (oy - cy) * zoom, fitW * zoom, fitH * zoom)
                val rw = (fs?.first ?: d?.widthPx ?: 0).toFloat(); val rh = (fs?.second ?: d?.heightPx ?: 0).toFloat()
                val unused = if (viewW > 0 && viewH > 0) 100.0 * (1 - (fitW * fitH) / (viewW * viewH)) else 0.0
                model.viewChanged(ZoomView(viewW, viewH, rw, rh, content), density.density, unused, zoom > 1.01f)
            }

            // The touch surface.
            Box(Modifier.fillMaxSize().pointerInput(mode) {
                awaitEachGesture {
                    val first = awaitFirstDown(requireUnconsumed = false)
                    interpreter.down(first.id.value.toInt(), first.position.x, first.position.y, first.uptimeMillis)
                    while (true) {
                        val ev = awaitPointerEvent()
                        val now = ev.changes.firstOrNull()?.uptimeMillis ?: 0L
                        val moves = ArrayList<Triple<Int, Float, Float>>()
                        for (c in ev.changes) {
                            val id = c.id.value.toInt()
                            when {
                                c.pressed && !c.previousPressed -> interpreter.down(id, c.position.x, c.position.y, c.uptimeMillis)
                                !c.pressed && c.previousPressed -> interpreter.up(id, c.uptimeMillis)
                                c.pressed -> moves.add(Triple(id, c.position.x, c.position.y))
                            }
                            c.consume()
                        }
                        // All fingers' new positions together, so a two-finger drag isn't mistaken for a pinch.
                        if (moves.isNotEmpty()) interpreter.moveAll(moves, now)
                        interpreter.tick(now)
                        if (ev.changes.none { it.pressed }) break
                    }
                }
            })

            LaunchedEffect(Unit) {
                // Long-press timer for the interpreter.
                while (true) { delay(50); interpreter.tick(android.os.SystemClock.uptimeMillis()) }
            }
            val zoomSink = remember { mutableStateOf<(TouchAction) -> Unit>({}) }
            zoomSink.value = { a ->
                if (a is TouchAction.Zoom) {
                    val nz = (zoom * a.scale).coerceIn(1f, 5f)
                    val cx = viewW / 2; val cy = viewH / 2
                    pan = if (nz == 1f) Offset.Zero else Offset(
                        (a.focusX - cx - (a.focusX - cx - pan.x) * nz / zoom).coerceIn(-viewW * (nz - 1) / 2, viewW * (nz - 1) / 2),
                        (a.focusY - cy - (a.focusY - cy - pan.y) * nz / zoom).coerceIn(-viewH * (nz - 1) / 2, viewH * (nz - 1) / 2),
                    )
                    zoom = nz
                } else {
                    model.onTouch(a)
                    // Trackpad mode, zoomed in: the view follows the pointer, so it never leaves the screen.
                    if (a is TouchAction.Move && zoom > 1.01f && mode == TouchMode.TRACKPAD) {
                        val cx = viewW / 2; val cy = viewH / 2
                        val sx = cx + pan.x + (ox + a.x * fitW - cx) * zoom
                        val sy = cy + pan.y + (oy + a.y * fitH - cy) * zoom
                        val mx = viewW * 0.15f; val my = viewH * 0.15f
                        val dx = when { sx < mx -> mx - sx; sx > viewW - mx -> (viewW - mx) - sx; else -> 0f }
                        val dy = when { sy < my -> my - sy; sy > viewH - my -> (viewH - my) - sy; else -> 0f }
                        if (dx != 0f || dy != 0f) {
                            val lx = viewW * (zoom - 1) / 2; val ly = viewH * (zoom - 1) / 2
                            pan = Offset((pan.x + dx).coerceIn(-lx, lx), (pan.y + dy).coerceIn(-ly, ly))
                        }
                    }
                }
            }
            // Pinch zooms the local view; everything else goes to the Mac.
            interpreter.emit = { a -> zoomSink.value(a) }
        }

        StatusOverlay(phase, model.hostStatus, true, model.endMessage, onUnlock = { unlockTapped() },
            onClose = { model.stop(); onClose() }, onReconnect = { model.reconnect() })

        val snackbar = remember { SnackbarHostState() }
        LaunchedEffect(model.notice) { model.notice?.let { snackbar.showSnackbar(it); model.notice = null } }
        Column(Modifier.align(Alignment.BottomCenter).windowInsetsPadding(WindowInsets.safeDrawing).imePadding().padding(12.dp),
            horizontalAlignment = Alignment.CenterHorizontally) {
            SnackbarHost(snackbar)
            model.transfer?.let { t ->
                Pill(Modifier.padding(bottom = 8.dp)) {
                    Column {
                        Text((if (t.sending) "Sending " else "Receiving ") + t.name, color = Color.White, maxLines = 1)
                        LinearProgressIndicator(progress = { if (t.size == 0L) 1f else t.done.toFloat() / t.size }, modifier = Modifier.width(200.dp))
                    }
                    TextButton(onClick = { model.cancelTransfers() }) { Text("Cancel", color = Amber) }
                }
            }
            // With the keyboard up the toolbar docks right above the key strip, so neither covers the other.
            if (keyboard) {
                SessionToolbar()
                Spacer(Modifier.height(8.dp))
                KeyStrip(model)
            }
        }

        // The toolbar floats and drags anywhere (the iPhone's FloatingBar): kept as a fraction of the free room, so it
        // survives rotation and folding; it snaps to the centre line and the bottom. A drag that starts on a button
        // never presses it (the drag consumes the gesture past the touch slop).
        if (!keyboard) BoxWithConstraints(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing)) {
            val density = LocalDensity.current
            val cw = with(density) { maxWidth.toPx() }; val ch = with(density) { maxHeight.toPx() }
            val margin = with(density) { 10.dp.toPx() }; val snap = with(density) { 24.dp.toPx() }
            var size by remember { mutableStateOf(IntSize.Zero) }
            var drag by remember { mutableStateOf<Offset?>(null) }
            val placement = fh.settings.toolbarPlacement
            val (px, py) = drag ?: placement.center(cw, ch, size.width.toFloat(), size.height.toFloat(), margin).let { Offset(it.first, it.second) }
            Box(Modifier
                .offset { IntOffset((px - size.width / 2f).roundToInt(), (py - size.height / 2f).roundToInt()) }
                .onSizeChanged { size = it }
                .pointerInput(cw, ch) {
                    detectDragGestures(
                        onDragStart = { drag = placement.center(cw, ch, size.width.toFloat(), size.height.toFloat(), margin).let { Offset(it.first, it.second) } },
                        onDragEnd = {
                            drag?.let { d -> fh.settings.updateToolbarPlacement(
                                FloatingPlacement.released(d.x, d.y, cw, ch, size.width.toFloat(), size.height.toFloat(), margin, snap)) }
                            drag = null
                        },
                        onDragCancel = { drag = null },
                    ) { change, amount -> change.consume(); drag = drag?.plus(amount) }
                }) {
                SessionToolbar()
            }
        }

        // Always there, so a hardware keyboard works too; the Keyboard button shows or hides the soft keyboard.
        KeyboardSink(model, show = keyboard, ctrlAsCmd = { fh.settings.ctrlAsCommand })
    }

    if (showUnlock) UnlockDialog(onDismiss = { showUnlock = false }, onUnlock = { pw, keep ->
        if (model.unlock(pw) && keep) pendingSave = pw
        showUnlock = false
    })
}

/**
 * The picture: the whole display in a view sized to the fitted rect, and a zoom-detail area (README §6) drawn over
 * it where that area sits. Both are TextureViews, so the zoom and pan transform them with everything else.
 */
@Composable
private fun VideoLayer(model: SessionModel, ox: Float, oy: Float, fitW: Float, fitH: Float) {
    val density = LocalDensity.current
    fun Float.px() = with(density) { this@px.toDp() }
    AndroidView(
        modifier = Modifier.offset { IntOffset(ox.roundToInt(), oy.roundToInt()) }.size(fitW.px(), fitH.px()),
        factory = { c -> VideoTextureView(c, "whole").also { v -> v.onNeedsFrame = { model.requestKeyframe() }; model.router.whole = v } },
        onRelease = { v -> if (model.router.whole === v) model.router.whole = null; v.release() },
    )
    val shown = model.areaShown
    val r = shown?.second?.rect
    AndroidView(
        modifier = if (r != null) Modifier.offset { IntOffset((ox + r.x * fitW).roundToInt(), (oy + r.y * fitH).roundToInt()) }
            .size((r.w * fitW).px(), (r.h * fitH).px()) else Modifier.size(1.dp).graphicsLayer { alpha = 0f },
        factory = { c -> VideoTextureView(c, "area").also { v -> model.router.area = v } },
        onRelease = { v -> if (model.router.area === v) model.router.area = null; v.release() },
    )
}

/** Holds the soft keyboard and hardware keys for the session (see KeyboardSinkView). */
@Composable
private fun KeyboardSink(model: SessionModel, show: Boolean, ctrlAsCmd: () -> Boolean) {
    var view by remember { mutableStateOf<KeyboardSinkView?>(null) }
    val target = remember(model) { MacTypingTarget(model, ctrlAsCmd) }
    AndroidView(
        modifier = Modifier.size(1.dp).graphicsLayer { alpha = 0f },
        factory = { c -> KeyboardSinkView(c).also { it.target = target; view = it; it.post { it.requestFocus() } } },
        onRelease = { target.releaseAll() },
    )
    LaunchedEffect(show, view) {
        val v = view ?: return@LaunchedEffect
        if (show) v.showKeyboard() else { v.hideKeyboard(); v.requestFocus() }
    }
}

@Composable
private fun StatusOverlay(
    phase: ClientPhase, status: D.HostStatus, canUnlock: Boolean, endMessage: String,
    onUnlock: () -> Unit, onClose: () -> Unit, onReconnect: () -> Unit,
) {
    Box(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing), contentAlignment = Alignment.Center) {
        when (phase) {
            is ClientPhase.Connecting, ClientPhase.Idle -> Column(horizontalAlignment = Alignment.CenterHorizontally) {
                CircularProgressIndicator(color = Color.White)
                Spacer(Modifier.height(12.dp))
                Text((phase as? ClientPhase.Connecting)?.stage ?: "Connecting…", color = Color.White)
            }
            ClientPhase.Reconnecting -> Pill(Modifier.align(Alignment.TopCenter).padding(top = 12.dp)) {
                CircularProgressIndicator(Modifier.size(14.dp), color = Color.White, strokeWidth = 2.dp)
                Spacer(Modifier.width(8.dp)); Text("Reconnecting…", color = Color.White)
            }
            is ClientPhase.Failed, is ClientPhase.Ended -> {
                val text = when (phase) {
                    is ClientPhase.Failed -> phase.message
                    is ClientPhase.Ended -> when (phase.reason) {
                        Peer.EndReason.END_REASON_HOTKEY -> "The session was ended on the Mac."
                        Peer.EndReason.END_REASON_REVOKED -> "The Mac removed this device."
                        Peer.EndReason.END_REASON_HOST_PAUSED -> "Sharing was paused on the Mac."
                        Peer.EndReason.END_REASON_REPLACED -> "Another session took over."
                        Peer.EndReason.END_REASON_ERROR -> endMessage.ifEmpty { "The connection to the Mac was lost." }
                        else -> "The session ended."
                    }
                    else -> ""
                }
                AlertDialog(
                    onDismissRequest = onClose,
                    title = { Text(if (phase is ClientPhase.Failed) "Couldn't connect" else "Session ended") },
                    text = { Text(text) },
                    confirmButton = { TextButton(onClick = onClose) { Text("OK") } },
                )
            }
            ClientPhase.Live -> if (status.screenLocked && canUnlock) {
                Pill(Modifier.align(Alignment.TopCenter).padding(top = 12.dp)) {
                    Icon(Icons.Filled.Lock, null, tint = Color.White, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(6.dp)); Text("Mac is locked", color = Color.White)
                    TextButton(onClick = onUnlock) { Text("Unlock", color = Amber) }
                }
            }
        }
    }
}

@Composable
private fun Pill(modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    Surface(modifier, shape = RoundedCornerShape(50), color = StageControl) {
        Row(Modifier.padding(horizontal = 14.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) { content() }
    }
}

@Composable
private fun Toolbar(
    open: Boolean, onToggle: () -> Unit, model: SessionModel, mode: TouchMode, onMode: (TouchMode) -> Unit,
    keyboard: Boolean, onKeyboard: () -> Unit, onEnd: () -> Unit, onResetZoom: () -> Unit,
) {
    val clipboard = LocalClipboardManager.current
    var menu by remember { mutableStateOf(false) }
    Surface(shape = RoundedCornerShape(28.dp), color = StageControl, contentColor = Color.White) {
        Row(Modifier.padding(4.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = onToggle) { Icon(if (open) Icons.Filled.ExpandMore else Icons.Filled.ExpandLess, if (open) "Hide toolbar" else "Show toolbar") }
            AnimatedVisibility(open) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onClick = onKeyboard) { Icon(Icons.Filled.Keyboard, "Keyboard", tint = if (keyboard) Amber else Color.White) }
                    IconButton(onClick = { onMode(if (mode == TouchMode.TRACKPAD) TouchMode.DIRECT else TouchMode.TRACKPAD) }) {
                        Icon(if (mode == TouchMode.TRACKPAD) Icons.Filled.Mouse else Icons.Filled.TouchApp,
                            if (mode == TouchMode.TRACKPAD) "Trackpad mode, switch to touch" else "Touch mode, switch to trackpad")
                    }
                    IconButton(onClick = { clipboard.getText()?.text?.let { model.type(it) } }) { Icon(Icons.Filled.ContentPaste, "Paste (types the copied text)") }
                    Box {
                        IconButton(onClick = { menu = true }) { Icon(Icons.Filled.Tune, "Session options") }
                        SessionMenu(model, expanded = menu, onDismiss = { menu = false }, onResetZoom = onResetZoom,
                            onSendClipboard = { clipboard.getText()?.text?.let { model.sendClipboard(it) } })
                    }
                    IconButton(onClick = onEnd) { Icon(Icons.Filled.Close, "End session", tint = Color(0xFFFF6B6B)) }
                }
            }
        }
    }
}

@Composable
private fun SessionMenu(model: SessionModel, expanded: Boolean, onDismiss: () -> Unit, onResetZoom: () -> Unit, onSendClipboard: () -> Unit) {
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris -> if (uris.isNotEmpty()) model.sendFiles(uris) }
    DropdownMenu(expanded = expanded, onDismissRequest = onDismiss) {
        if (model.features.files) {
            DropdownMenuItem(leadingIcon = { Icon(Icons.Filled.UploadFile, null) }, text = { Text("Send Files to Mac…") },
                onClick = { picker.launch(arrayOf("*/*")); onDismiss() })
            DropdownMenuItem(leadingIcon = { Icon(Icons.Filled.Download, null) }, text = { Text("Get What's Copied on Mac") },
                onClick = { model.getMacClipboard(); onDismiss() })
            HorizontalDivider()
        }
        Text("Quality", style = MaterialTheme.typography.labelMedium, modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp))
        listOf(Peer.QualityPreset.QUALITY_PRESET_AUTO to "Auto", Peer.QualityPreset.QUALITY_PRESET_HIGH to "High",
            Peer.QualityPreset.QUALITY_PRESET_BALANCED to "Balanced", Peer.QualityPreset.QUALITY_PRESET_LOW to "Low").forEach { (p, label) ->
            DropdownMenuItem(text = { Text((if (model.quality == p) "✓ " else "   ") + label) }, onClick = { model.changeQuality(p); onDismiss() })
        }
        val list = model.displayList
        if (model.features.displaySelect && list != null && list.displaysCount > 1) {
            HorizontalDivider()
            Text("Display", style = MaterialTheme.typography.labelMedium, modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp))
            list.displaysList.forEach { d ->
                DropdownMenuItem(text = { Text((if (d.displayId == list.currentDisplayId) "✓ " else "   ") + d.name.ifEmpty { "Display ${d.displayId}" }) },
                    onClick = { model.selectDisplay(d.displayId); onDismiss() })
            }
        }
        if (model.features.resolution && list != null && list.modesCount > 0) {
            HorizontalDivider()
            Text("Resolution", style = MaterialTheme.typography.labelMedium, modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp))
            DropdownMenuItem(text = { Text("The Mac's own") }, onClick = { model.setResolution(null); onDismiss() })
            list.modesList.take(6).forEach { m ->
                DropdownMenuItem(text = { Text("${m.widthPt} × ${m.heightPt}" + if (m.hidpi) " (HiDPI)" else "") }, onClick = { model.setResolution(m); onDismiss() })
            }
        }
        if (model.features.privacyScreen) {
            HorizontalDivider()
            val on = model.privacy != D.PrivacyScreen.PRIVACY_SCREEN_OFF
            DropdownMenuItem(leadingIcon = { Icon(Icons.Filled.VisibilityOff, null) },
                text = { Text(if (on) "Show Mac's Screen" else "Hide Mac's Screen") },
                onClick = { model.setPrivacy(if (on) D.PrivacyScreen.PRIVACY_SCREEN_OFF else D.PrivacyScreen.PRIVACY_SCREEN_FROSTED); onDismiss() })
        }
        HorizontalDivider()
        DropdownMenuItem(text = { Text("Send Clipboard to Mac") }, onClick = { onSendClipboard(); onDismiss() })
        DropdownMenuItem(text = { Text("Reset Zoom") }, onClick = { onResetZoom(); onDismiss() })
        DropdownMenuItem(leadingIcon = { Icon(Icons.Filled.Refresh, null) }, text = { Text("Reconnect") }, onClick = { model.reconnect(); onDismiss() })
    }
}

/** Esc, Tab, modifiers (sticky until the next key), arrows and the function row, above the keyboard. */
@Composable
private fun KeyStrip(model: SessionModel) {
    fun tap(usage: Int) {
        model.tapKey(usage, model.sticky.toList())
        model.clearSticky()
    }
    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        listOf("⌃" to HID.LEFT_CONTROL, "⌥" to HID.LEFT_ALT, "⌘" to HID.LEFT_GUI, "⇧" to HID.LEFT_SHIFT).forEach { (label, u) ->
            FilterChip(selected = u in model.sticky, onClick = { model.toggleSticky(u) },
                colors = FilterChipDefaults.filterChipColors(containerColor = StageControl, labelColor = Color.White,
                    selectedContainerColor = Amber, selectedLabelColor = Color.Black),
                label = { Text(label) })
        }
        listOf("esc" to HID.ESCAPE, "tab" to HID.TAB, "←" to HID.LEFT, "↑" to HID.UP, "↓" to HID.DOWN, "→" to HID.RIGHT,
            "⌫" to HID.BACKSPACE, "⌦" to HID.DELETE_FORWARD, "home" to HID.HOME, "end" to HID.END, "pg↑" to HID.PAGE_UP, "pg↓" to HID.PAGE_DOWN,
        ).plus((1..12).map { "F$it" to HID.F1 + it - 1 }).forEach { (label, u) ->
            AssistChip(onClick = { tap(u) }, label = { Text(label) },
                colors = AssistChipDefaults.assistChipColors(containerColor = StageControl, labelColor = Color.White))
        }
    }
}


@Composable
private fun UnlockDialog(onDismiss: () -> Unit, onUnlock: (String, Boolean) -> Unit) {
    var pw by remember { mutableStateOf("") }
    var keep by remember { mutableStateOf(false) }
    AlertDialog(
        onDismissRequest = { pw = ""; onDismiss() },
        title = { Text("Unlock the Mac") },
        text = {
            Column {
                Text("Farhand types the password into the Mac's lock screen.")
                Spacer(Modifier.height(8.dp))
                OutlinedTextField(pw, { pw = it.take(1024) }, label = { Text("Mac password") }, singleLine = true,
                    visualTransformation = PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, imeAction = ImeAction.Done),
                    keyboardActions = KeyboardActions(onDone = { if (pw.isNotEmpty()) { onUnlock(pw, keep); pw = "" } }))
                // The whole row toggles, label included.
                Row(Modifier.fillMaxWidth().toggleable(value = keep, role = androidx.compose.ui.semantics.Role.Checkbox, onValueChange = { keep = it }),
                    verticalAlignment = Alignment.CenterVertically) {
                    Checkbox(checked = keep, onCheckedChange = null)
                    Text("Save on this device")
                }
            }
        },
        confirmButton = { Button(onClick = { onUnlock(pw, keep); pw = "" }, enabled = pw.isNotEmpty()) { Text("Unlock") } },
        dismissButton = { TextButton(onClick = { pw = ""; onDismiss() }) { Text("Cancel") } },
    )
}
