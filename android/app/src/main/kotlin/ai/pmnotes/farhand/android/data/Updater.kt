package ai.pmnotes.farhand.android.data

import ai.pmnotes.farhand.android.BuildConfig
import ai.pmnotes.farhand.core.AndroidRelease
import ai.pmnotes.farhand.core.SelfUpdateClient
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings as AndroidSettings
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.io.File
import java.security.MessageDigest

/**
 * Updates for the build downloaded from farhand.pmnotes.ai (not from a store): checks `downloads/android.json` about
 * once a day, downloads the APK, checks its SHA-256, package name, version and signing certificate, and hands it to
 * the system installer, which asks the user once. Off in Debug builds and in store builds (`BuildConfig.SELF_UPDATE`).
 */
class Updater(private val context: Context) {
    sealed class State {
        object Idle : State()
        data class Available(val release: AndroidRelease) : State()
        data class Downloading(val release: AndroidRelease, val done: Long) : State()
        /** The user has to allow Farhand to install apps first (Settings › Install unknown apps). */
        data class NeedsPermission(val release: AndroidRelease) : State()
        object Installing : State()
        data class Failed(val release: AndroidRelease, val message: String) : State()
    }

    var state by mutableStateOf<State>(State.Idle)
        private set

    val enabled: Boolean get() = BuildConfig.SELF_UPDATE && !BuildConfig.DEBUG

    private val prefs = context.getSharedPreferences("farhand_updates", Context.MODE_PRIVATE)
    private val client = SelfUpdateClient(userAgent = "Farhand-Android/${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})")
    private val dir get() = File(context.cacheDir, "updates")

    /**
     * Checks at most once every 20 hours unless [force]; keeps a found update across launches until installed.
     * False when the server couldn't be reached.
     */
    suspend fun check(force: Boolean = false): Boolean {
        if (!enabled || state is State.Downloading || state is State.Installing) return true
        val now = System.currentTimeMillis()
        if (!force && now - prefs.getLong("lastCheck", 0) < 20 * 3_600_000L) {
            prefs.getString("found", null)?.let(AndroidRelease::parse)?.takeIf { it.isUpdateFor(BuildConfig.VERSION_CODE, Build.VERSION.SDK_INT) }
                ?.let { if (state is State.Idle) state = State.Available(it) }
            return true
        }
        val r = runCatching { client.latest() }.getOrNull() ?: return false
        prefs.edit().putLong("lastCheck", now).apply()
        if (r.isUpdateFor(BuildConfig.VERSION_CODE, Build.VERSION.SDK_INT)) {
            prefs.edit().putString("found", """{"latest":{"version":"${r.version}","build":${r.build},"apk":"${r.apk}","sha256":"${r.sha256}","bytes":${r.bytes},"min_sdk":${r.minSdk},"date":"${r.date}"}}""").apply()
            state = State.Available(r)
        } else {
            prefs.edit().remove("found").apply()
            dir.deleteRecursively()
            state = State.Idle
        }
        return true
    }

    /** Download, verify and start the system's install prompt. */
    suspend fun install(release: AndroidRelease) {
        if (!context.packageManager.canRequestPackageInstalls()) { state = State.NeedsPermission(release); return }
        try {
            state = State.Downloading(release, 0)
            val apk = client.download(release, File(dir, release.apk)) { done -> state = State.Downloading(release, done) }
            verify(apk, release)
            state = State.Installing
            commit(apk, silent = false)
        } catch (e: Exception) {
            state = State.Failed(release, e.message ?: "The update couldn't be installed.")
        }
    }

    /**
     * Android 12+ lets an app update itself without asking once it is its own installer of record, which it is after
     * its first in-app update (the first one, installed by the browser, needs one confirmation).
     */
    fun canAutoInstall(): Boolean {
        if (Build.VERSION.SDK_INT < 31 || !context.packageManager.canRequestPackageInstalls()) return false
        val installer = runCatching { context.packageManager.getInstallSourceInfo(context.packageName).installingPackageName }.getOrNull()
        return installer == context.packageName
    }

    /** A verified download waiting for a moment with no session (see [installWhenIdle]). */
    @Volatile private var ready: Pair<AndroidRelease, File>? = null

    /** Downloads and verifies an available update in the background when it can be installed without asking. */
    suspend fun prefetch() {
        val r = (state as? State.Available)?.release ?: return
        if (!canAutoInstall() || ready?.first == r) return
        runCatching {
            val apk = client.download(r, File(dir, r.apk))
            verify(apk, r)
            ready = r to apk
        }
    }

    /**
     * Installs a prefetched update with no prompt. Called when the app leaves the screen and no session or terminal is
     * open, so an update never cuts off a session (the Mac's IdleInstallGate rule); the app restarts into it.
     */
    fun installWhenIdle(sessionOpen: Boolean): Boolean {
        val (r, apk) = ready ?: return false
        if (sessionOpen || !canAutoInstall() || !apk.exists() || state !is State.Available) return false
        ready = null
        return runCatching { state = State.Installing; commit(apk, silent = true); true }
            .getOrElse { state = State.Available(r); false }
    }

    /** Opens Settings › Install unknown apps for Farhand. */
    fun openPermissionSettings() {
        context.startActivity(Intent(AndroidSettings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${context.packageName}"))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    fun permissionGranted(): Boolean = context.packageManager.canRequestPackageInstalls()

    /** The system installer refused or the user cancelled: offer the update again. */
    internal fun installFailed(message: String?, offerAgain: Boolean = false) {
        val r = prefs.getString("found", null)?.let(AndroidRelease::parse) ?: run { state = State.Idle; return }
        if (offerAgain) { state = State.Available(r); return }
        state = State.Failed(r, if (message.isNullOrBlank()) "The update wasn't installed." else "The update wasn't installed ($message).")
    }

    fun dismissFailure() { (state as? State.Failed)?.let { state = State.Available(it.release) } }

    /** Same package, the announced build, and signed by exactly the certificates this app is signed with. */
    private fun verify(apk: File, release: AndroidRelease) {
        val pm = context.packageManager
        @Suppress("DEPRECATION")
        val flags = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES else PackageManager.GET_SIGNATURES
        val theirs = pm.getPackageArchiveInfo(apk.path, flags) ?: throw IllegalStateException("The download isn't a valid app.")
        val ours = pm.getPackageInfo(context.packageName, flags)
        if (theirs.packageName != context.packageName) throw IllegalStateException("The download is a different app.")
        if (versionCode(theirs) != release.build.toLong()) throw IllegalStateException("The download isn't the announced version.")
        if (certs(theirs) != certs(ours) || certs(ours).isEmpty()) throw IllegalStateException("The download isn't signed by Farhand.")
    }

    @Suppress("DEPRECATION")
    private fun versionCode(p: PackageInfo): Long = if (Build.VERSION.SDK_INT >= 28) p.longVersionCode else p.versionCode.toLong()

    @Suppress("DEPRECATION")
    private fun certs(p: PackageInfo): Set<String> {
        val sigs = if (Build.VERSION.SDK_INT >= 28) {
            val info = p.signingInfo ?: return emptySet()
            if (info.hasMultipleSigners()) info.apkContentsSigners else info.signingCertificateHistory
        } else p.signatures
        return sigs.orEmpty().map { SelfUpdateClient.hex(MessageDigest.getInstance("SHA-256").digest(it.toByteArray())) }.toSet()
    }

    private fun commit(apk: File, silent: Boolean) {
        val installer = context.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
            setAppPackageName(context.packageName)
            if (silent && Build.VERSION.SDK_INT >= 31) setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
        }
        val id = installer.createSession(params)
        installer.openSession(id).use { s ->
            s.openWrite("base.apk", 0, apk.length()).use { out -> apk.inputStream().use { it.copyTo(out) }; s.fsync(out) }
            val intent = Intent(context, InstallResultReceiver::class.java).putExtra(InstallResultReceiver.SILENT, silent)
            val pi = PendingIntent.getBroadcast(context, id, intent,
                PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0))
            s.commit(pi.intentSender)
        }
    }
}

/** The installer's answer: shows the system's confirmation when it needs one; the app restarts into the new version. */
class InstallResultReceiver : BroadcastReceiver() {
    companion object { const val SILENT = "farhand.silent" }

    override fun onReceive(context: Context, intent: Intent) {
        when (intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
            // A silent update that Android wants confirmed after all: offer it on the home screen instead of popping a
            // window up from the background.
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                if (intent.getBooleanExtra(SILENT, false)) {
                    (context.applicationContext as? ai.pmnotes.farhand.android.FarhandApp)?.updater?.installFailed(null, offerAgain = true)
                    return
                }
                @Suppress("DEPRECATION")
                val confirm = if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                else intent.getParcelableExtra(Intent.EXTRA_INTENT)
                confirm?.let { context.startActivity(it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
            }
            PackageInstaller.STATUS_SUCCESS -> Unit
            else -> {
                val app = context.applicationContext as? ai.pmnotes.farhand.android.FarhandApp ?: return
                app.updater.installFailed(intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE))
            }
        }
    }
}
