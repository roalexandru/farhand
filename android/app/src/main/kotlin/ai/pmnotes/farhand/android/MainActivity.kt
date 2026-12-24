package ai.pmnotes.farhand.android

import ai.pmnotes.farhand.android.ui.FarhandTheme
import ai.pmnotes.farhand.android.ui.HomeScreen
import ai.pmnotes.farhand.android.ui.PairScreen
import ai.pmnotes.farhand.android.ui.SessionScreen
import ai.pmnotes.farhand.android.ui.SettingsScreen
import ai.pmnotes.farhand.android.ui.TerminalScreen
import android.content.Intent
import android.os.Build
import android.os.Bundle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.fragment.app.FragmentActivity
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import android.net.Uri

class MainActivity : FragmentActivity() {
    /** A pairing link that opened the app (the QR's universal link). */
    private var pendingInvite by mutableStateOf<String?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        pendingInvite = inviteFrom(intent)
        // The app switcher shows the last screen: a Mac's desktop or a terminal. Keep it blank.
        if (Build.VERSION.SDK_INT >= 33) setRecentsScreenshotEnabled(false)
        else window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
        setContent {
            FarhandTheme {
                val dark = androidx.compose.foundation.isSystemInDarkTheme()
                LaunchedEffect(dark) { ai.pmnotes.farhand.android.ui.SystemBars.systemTheme(this@MainActivity, dark) }
                val nav = rememberNavController()
                LaunchedEffect(pendingInvite) {
                    val link = pendingInvite ?: return@LaunchedEffect
                    pendingInvite = null
                    nav.navigate("pair?link=${Uri.encode(link)}") { launchSingleTop = true }
                }
                NavHost(nav, startDestination = "home") {
                    composable("home") {
                        HomeScreen(
                            onConnect = { id -> nav.navigate("session/$id") },
                            onTerminal = { id -> nav.navigate("terminal/$id") },
                            onPair = { nav.navigate("pair") },
                            onSettings = { nav.navigate("settings") },
                        )
                    }
                    composable("pair?link={link}", arguments = listOf(navArgument("link") { type = NavType.StringType; nullable = true; defaultValue = null })) {
                        PairScreen(initialLink = it.arguments?.getString("link"), onDone = { nav.popBackStack() })
                    }
                    composable("session/{id}") { SessionScreen(it.arguments?.getString("id").orEmpty(), onClose = { nav.popBackStack() }) }
                    composable("terminal/{id}") { TerminalScreen(it.arguments?.getString("id").orEmpty(), onClose = { nav.popBackStack() }) }
                    composable("settings") { SettingsScreen(onBack = { nav.popBackStack() }) }
                }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        farhand.flushTelemetry(force = false)
    }

    override fun onStop() {
        super.onStop()
        // Going to the background: send what's queued, and install a downloaded update if nothing is open.
        farhand.flushTelemetry(force = true)
        if (!isChangingConfigurations) farhand.updater.installWhenIdle(sessionOpen = farhand.openSessions > 0)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        inviteFrom(intent)?.let { pendingInvite = it }
    }

    private fun inviteFrom(i: Intent?): String? =
        i?.takeIf { it.action == Intent.ACTION_VIEW }?.dataString?.takeIf { it.contains("#") }
}
