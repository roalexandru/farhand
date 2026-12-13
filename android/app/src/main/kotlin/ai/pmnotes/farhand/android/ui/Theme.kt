package ai.pmnotes.farhand.android.ui

import android.os.Build
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext

/** Session and terminal screens stay dark whatever the system theme (like `Theme.stage` on iOS). */
val Stage = Color(0xFF0E1014)
val StageControl = Color(0xCC1E2128)
val Amber = Color(0xFFF2A93B)

private val Light = lightColorScheme(primary = Color(0xFF3557C9), secondary = Color(0xFF5B6273), tertiary = Amber)
private val Dark = darkColorScheme(primary = Color(0xFFB3C5FF), secondary = Color(0xFFC2C6D9), tertiary = Amber)

@Composable
fun FarhandTheme(content: @Composable () -> Unit) {
    val dark = isSystemInDarkTheme()
    val ctx = LocalContext.current
    // Material You: follow the wallpaper colors on Android 12+.
    val scheme = when {
        Build.VERSION.SDK_INT >= 31 -> if (dark) dynamicDarkColorScheme(ctx) else dynamicLightColorScheme(ctx)
        dark -> Dark
        else -> Light
    }
    MaterialTheme(colorScheme = scheme, content = content)
}

/**
 * Status and navigation bar icon colour. Session and terminal screens are always dark ("stage"), the rest follow
 * the system theme, also when it changes while the app is open (the activity handles uiMode itself).
 */
object SystemBars {
    private var stage = 0
    private var dark = false

    fun systemTheme(activity: android.app.Activity, systemDark: Boolean) { dark = systemDark; apply(activity) }
    fun enterStage(activity: android.app.Activity) { stage++; apply(activity) }
    fun leaveStage(activity: android.app.Activity) { stage = maxOf(0, stage - 1); apply(activity) }

    private fun apply(activity: android.app.Activity) {
        val c = androidx.core.view.WindowCompat.getInsetsController(activity.window, activity.window.decorView)
        val lightIcons = stage > 0 || dark
        c.isAppearanceLightStatusBars = !lightIcons
        c.isAppearanceLightNavigationBars = !lightIcons
    }
}
