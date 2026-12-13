package ai.pmnotes.farhand.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.TimeUnit

/**
 * The newest Android build, as `downloads/android.json` on the official server describes it (written by
 * scripts/release-android.sh). The app downloads only from the official server, only a file name from this list,
 * and installs it only when its SHA-256 matches and it is signed by the same certificate as the running app (the
 * platform refuses any other signer for an update anyway).
 */
data class AndroidRelease(
    val version: String,
    val build: Int,
    val apk: String,
    val sha256: String,
    val bytes: Long,
    val minSdk: Int,
    val date: String,
) {
    companion object {
        private val VERSION = Regex("""^\d{1,4}\.\d{1,4}\.\d{1,4}$""")
        private val APK = Regex("""^[A-Za-z0-9._-]{1,80}\.apk$""")
        private val HEX64 = Regex("""^[0-9a-f]{64}$""")
        /** Largest APK we'll download (today's is ~20 MB). */
        const val MAX_BYTES = 200L * 1024 * 1024

        /** The `latest` entry of android.json, or null when anything about it is off. */
        fun parse(json: String): AndroidRelease? = runCatching {
            val o = JSONObject(json).getJSONObject("latest")
            val r = AndroidRelease(
                version = o.getString("version"), build = o.getInt("build"), apk = o.getString("apk"),
                sha256 = o.getString("sha256").lowercase(), bytes = o.getLong("bytes"),
                minSdk = o.optInt("min_sdk", 26), date = o.optString("date", ""),
            )
            r.takeIf {
                VERSION.matches(it.version) && it.build > 0 && APK.matches(it.apk) && it.apk != "latest.apk" &&
                    HEX64.matches(it.sha256) && it.bytes in 1..MAX_BYTES
            }
        }.getOrNull()
    }

    /** Worth offering to a device running [currentBuild] on API level [sdk]. */
    fun isUpdateFor(currentBuild: Int, sdk: Int): Boolean = build > currentBuild && sdk >= minSdk
}

class SelfUpdateException(message: String) : Exception(message)

/** Fetches the release list and the APK from the official server. */
class SelfUpdateClient(
    private val base: String = "https://farhand.pmnotes.ai",
    private val userAgent: String,
    private val http: OkHttpClient = OkHttpClient.Builder().connectTimeout(15, TimeUnit.SECONDS).readTimeout(60, TimeUnit.SECONDS).build(),
) {
    suspend fun latest(): AndroidRelease? = withContext(Dispatchers.IO) {
        val req = Request.Builder().url("$base/downloads/android.json").header("User-Agent", userAgent).build()
        http.newCall(req).execute().use { r ->
            if (!r.isSuccessful) return@withContext null
            AndroidRelease.parse(r.body?.string() ?: return@withContext null)
        }
    }

    /** Downloads the release's APK into [dest], checking size and SHA-256; [progress] gets bytes so far. */
    suspend fun download(release: AndroidRelease, dest: File, progress: (Long) -> Unit = {}): File = withContext(Dispatchers.IO) {
        val req = Request.Builder().url("$base/downloads/${release.apk}?src=app").header("User-Agent", userAgent).build()
        dest.parentFile?.mkdirs()
        val tmp = File(dest.path + ".part")
        try {
            http.newCall(req).execute().use { r ->
                if (!r.isSuccessful) throw SelfUpdateException("download failed (${r.code})")
                val body = r.body ?: throw SelfUpdateException("empty download")
                val md = MessageDigest.getInstance("SHA-256")
                var total = 0L
                body.byteStream().use { input ->
                    tmp.outputStream().use { out ->
                        val buf = ByteArray(64 * 1024)
                        while (true) {
                            val n = input.read(buf)
                            if (n < 0) break
                            total += n
                            if (total > release.bytes) throw SelfUpdateException("download larger than announced")
                            md.update(buf, 0, n); out.write(buf, 0, n)
                            progress(total)
                        }
                    }
                }
                if (total != release.bytes) throw SelfUpdateException("download incomplete")
                if (!hex(md.digest()).equals(release.sha256, ignoreCase = true)) throw SelfUpdateException("download corrupted (checksum)")
            }
            if (dest.exists()) dest.delete()
            if (!tmp.renameTo(dest)) throw SelfUpdateException("couldn't save the download")
            dest
        } finally {
            tmp.delete()
        }
    }

    companion object {
        fun hex(b: ByteArray) = b.joinToString("") { "%02x".format(it) }
    }
}
