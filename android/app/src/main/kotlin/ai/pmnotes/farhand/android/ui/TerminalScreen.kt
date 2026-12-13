package ai.pmnotes.farhand.android.ui

import ai.pmnotes.farhand.android.session.SessionModel
import ai.pmnotes.farhand.core.ClientPhase
import ai.pmnotes.farhand.core.terminal.Cell
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.isImeVisible
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.AssistChip
import androidx.compose.material3.AssistChipDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.viewmodel.compose.viewModel
import ai.pmnotes.farhand.android.farhand
import androidx.compose.ui.platform.LocalContext

private val TermFg = Color(0xFFE6E6E6)
private val TermBg = Color(0xFF0E1014)

/** Taps on the terminal: bring the soft keyboard back. */
private val focusTaps = kotlinx.coroutines.flow.MutableSharedFlow<Unit>(extraBufferCapacity = 1)

@OptIn(ExperimentalMaterial3Api::class, androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
fun TerminalScreen(hostId: String, onClose: () -> Unit) {
    val model: SessionModel = viewModel()
    val fh = LocalContext.current.farhand
    LaunchedEffect(hostId) { model.start(hostId, terminalOnly = true) }
    BackHandler { model.end(); onClose() }
    var ctrl by remember { mutableStateOf(false) }
    // The terminal stays dark whatever the system theme: light status bar icons.
    val activity = LocalContext.current as android.app.Activity
    androidx.compose.runtime.DisposableEffect(Unit) {
        val bars = androidx.core.view.WindowCompat.getInsetsController(activity.window, activity.window.decorView)
        val wasLight = bars.isAppearanceLightStatusBars
        val wasLightNav = bars.isAppearanceLightNavigationBars
        bars.isAppearanceLightStatusBars = false
        bars.isAppearanceLightNavigationBars = false
        onDispose { bars.isAppearanceLightStatusBars = wasLight; bars.isAppearanceLightNavigationBars = wasLightNav }
    }

    // Landscape on a phone with the keyboard up leaves little height: the title bar gives way to the terminal.
    val short = androidx.compose.ui.platform.LocalConfiguration.current.screenHeightDp < 500
    val imeUp = androidx.compose.foundation.layout.WindowInsets.isImeVisible
    Scaffold(
        containerColor = TermBg,
        topBar = {
            if (!(short && imeUp)) TopAppBar(
                title = { Text(model.terminal.title.ifEmpty { displayName(fh, hostId) }, color = TermFg, maxLines = 1) },
                navigationIcon = { IconButton(onClick = { model.end(); onClose() }) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Close terminal", tint = TermFg) } },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = TermBg),
            )
        },
    ) { padding ->
        Column(Modifier.padding(padding).consumeWindowInsets(padding).fillMaxSize().imePadding()) {
            Box(Modifier.weight(1f).fillMaxWidth()) {
                when (val p = model.phase) {
                    is ClientPhase.Connecting, ClientPhase.Idle ->
                        Column(Modifier.align(Alignment.Center), horizontalAlignment = Alignment.CenterHorizontally) {
                            CircularProgressIndicator(color = TermFg)
                            Text((p as? ClientPhase.Connecting)?.stage ?: "Connecting…", color = TermFg, modifier = Modifier.padding(top = 12.dp))
                        }
                    is ClientPhase.Failed -> Text(p.message, color = TermFg, modifier = Modifier.align(Alignment.Center).padding(24.dp))
                    else -> TerminalView(model, ctrl = ctrl, onCtrlUsed = { ctrl = false })
                }
                model.terminalExited?.let { Text(it, color = Amber, modifier = Modifier.align(Alignment.BottomCenter).padding(8.dp)) }
            }
            TerminalKeys(model, ctrl, onCtrl = { ctrl = !ctrl })
        }
    }
}

@Composable
private fun TerminalView(model: SessionModel, ctrl: Boolean, onCtrlUsed: () -> Unit) {
    val measurer = rememberTextMeasurer()
    val style = TextStyle(fontFamily = FontFamily.Monospace, fontSize = 13.sp, color = TermFg)
    val cell = remember { measurer.measure("M", style).size }
    var scrollBack by remember { mutableIntStateOf(0) }
    val focus = remember { FocusRequester() }
    val version = model.terminalVersion  // read so the canvas redraws on output
    val buf = model.terminal

    BoxWithConstraints(Modifier.fillMaxSize().background(TermBg).padding(horizontal = 4.dp)) {
        val cols = (constraints.maxWidth / cell.width.coerceAtLeast(1)).coerceIn(10, 400)
        val rows = (constraints.maxHeight / cell.height.coerceAtLeast(1)).coerceIn(1, 200)
        LaunchedEffect(cols, rows) { model.terminalResize(cols, rows) }
        LaunchedEffect(version) { scrollBack = 0 }

        Canvas(Modifier.fillMaxSize()
            .pointerInput(Unit) { detectTapGestures { focusTaps.tryEmit(Unit) } }
            .pointerInput(Unit) {
                detectVerticalDragGestures { _, dy ->
                    scrollBack = (scrollBack + (dy / cell.height).toInt()).coerceIn(0, buf.scrollbackSize())
                }
            }) {
            @Suppress("UNUSED_EXPRESSION") version
            val first = buf.scrollbackSize() - scrollBack
            for (r in 0 until buf.rows) {
                val line = buf.line(first + r)
                val y = r * cell.height.toFloat()
                // While the size changes (rotation, keyboard), the buffer can be bigger than the canvas for a frame.
                if (y + cell.height > size.height) break
                for (c in 0 until minOf(buf.cols, line.size)) {
                    if ((c + 1) * cell.width > size.width) break
                    val cl = line[c]
                    var fg = if (cl.fg == Cell.DEFAULT) TermFg else Color(cl.fg)
                    var bg = if (cl.bg == Cell.DEFAULT) Color.Transparent else Color(cl.bg)
                    if (cl.inverse) { val t = fg; fg = if (bg == Color.Transparent) TermBg else bg; bg = t }
                    val isCursor = scrollBack == 0 && buf.cursorVisible && r == buf.cursorY && c == buf.cursorX
                    if (isCursor) { bg = TermFg; fg = TermBg }
                    val x = c * cell.width.toFloat()
                    if (bg != Color.Transparent) drawRect(bg, Offset(x, y), Size(cell.width.toFloat(), cell.height.toFloat()))
                    if (cl.ch != ' '.code) {
                        drawText(measurer, String(Character.toChars(cl.ch)), Offset(x, y), style.copy(
                            color = fg, fontWeight = if (cl.bold) FontWeight.Bold else FontWeight.Normal,
                            fontStyle = if (cl.italic) FontStyle.Italic else FontStyle.Normal,
                            textDecoration = if (cl.underline) TextDecoration.Underline else null))
                    }
                }
            }
        }
        TerminalInputSink(model, focus, ctrl, onCtrlUsed)
    }
}

/** Soft keyboard and hardware keys for the shell (see KeyboardSinkView). */
@Composable
private fun TerminalInputSink(model: SessionModel, focus: FocusRequester, ctrl: Boolean, onCtrlUsed: () -> Unit) {
    val ctrlNow = androidx.compose.runtime.rememberUpdatedState(ctrl)
    val used = androidx.compose.runtime.rememberUpdatedState(onCtrlUsed)
    var view by remember { mutableStateOf<ai.pmnotes.farhand.android.session.KeyboardSinkView?>(null) }
    val target = remember(model) { ai.pmnotes.farhand.android.session.TerminalTypingTarget(model, { ctrlNow.value }, { used.value() }) }
    androidx.compose.ui.viewinterop.AndroidView(
        modifier = Modifier.size(1.dp).graphicsLayer { alpha = 0f },
        factory = { c -> ai.pmnotes.farhand.android.session.KeyboardSinkView(c).also { it.target = target; view = it; it.post { it.showKeyboard() } } },
    )
    // A tap on the terminal brings the keyboard back.
    LaunchedEffect(focus, view) {
        focusTaps.collect { view?.showKeyboard() }
    }
}

@Composable
private fun TerminalKeys(model: SessionModel, ctrl: Boolean, onCtrl: () -> Unit) {
    val app = model.terminal.applicationCursorKeys
    fun arrow(c: Char) = (if (app) "\u001BO$c" else "\u001B[$c").toByteArray()
    Row(Modifier.fillMaxWidth().background(TermBg).windowInsetsPadding(WindowInsets.safeDrawing.only(androidx.compose.foundation.layout.WindowInsetsSides.Horizontal))
        .horizontalScroll(rememberScrollState()).padding(8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        val chip = AssistChipDefaults.assistChipColors(containerColor = StageControl, labelColor = TermFg)
        AssistChip(onClick = { model.terminalInput(byteArrayOf(0x1B)) }, label = { Text("esc") }, colors = chip)
        FilterChip(selected = ctrl, onClick = onCtrl, label = { Text("ctrl") })
        AssistChip(onClick = { model.terminalInput(byteArrayOf(0x09)) }, label = { Text("tab") }, colors = chip)
        AssistChip(onClick = { model.terminalInput(byteArrayOf(0x03)) }, label = { Text("^C") }, colors = chip)
        listOf("←" to 'D', "↑" to 'A', "↓" to 'B', "→" to 'C').forEach { (l, c) ->
            AssistChip(onClick = { model.terminalInput(arrow(c)) }, label = { Text(l) }, colors = chip)
        }
        listOf("|", "/", "~", "-", "*").forEach { s ->
            AssistChip(onClick = { model.terminalInput(s.toByteArray()) }, label = { Text(s) }, colors = chip)
        }
    }
}
