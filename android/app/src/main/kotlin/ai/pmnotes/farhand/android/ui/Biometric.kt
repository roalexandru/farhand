package ai.pmnotes.farhand.android.ui

import android.app.KeyguardManager
import android.os.Build
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricManager.Authenticators.BIOMETRIC_STRONG
import androidx.biometric.BiometricManager.Authenticators.BIOMETRIC_WEAK
import androidx.biometric.BiometricManager.Authenticators.DEVICE_CREDENTIAL
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity

/**
 * "Require unlock to connect" (the iPhone's Require Face ID): biometrics, or the screen lock.
 *
 * BIOMETRIC_STRONG or DEVICE_CREDENTIAL is not supported before Android 11, where canAuthenticate reports an error;
 * treating that as "nothing to ask" let the gate fail open on Android 9 and 10. So each API level gets a supported set,
 * and the gate lets a connection through only when the device has no screen lock at all.
 */
object ConnectGate {
    private val authenticators: Int =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) BIOMETRIC_STRONG or DEVICE_CREDENTIAL
        else BIOMETRIC_WEAK or DEVICE_CREDENTIAL

    /** Whether the system can ask: a fingerprint, a face or the screen lock is set up and supported. */
    fun available(activity: FragmentActivity): Boolean =
        BiometricManager.from(activity).canAuthenticate(authenticators) == BiometricManager.BIOMETRIC_SUCCESS

    /** No screen lock at all: there is nothing to ask for, so the setting cannot be turned on (and does not block). */
    fun hasNoScreenLock(activity: FragmentActivity): Boolean =
        !(activity.getSystemService(KeyguardManager::class.java)?.isDeviceSecure ?: true)

    fun authenticate(activity: FragmentActivity, title: String, onResult: (Boolean) -> Unit) {
        if (!available(activity)) {
            // Unavailable but the device is secured (a prompt we can't show): deny. Only a device with no lock passes.
            return onResult(hasNoScreenLock(activity))
        }
        val prompt = BiometricPrompt(activity, ContextCompat.getMainExecutor(activity), object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) = onResult(true)
            override fun onAuthenticationError(errorCode: Int, errString: CharSequence) = onResult(false)
        })
        prompt.authenticate(
            BiometricPrompt.PromptInfo.Builder()
                .setTitle(title)
                .setAllowedAuthenticators(authenticators)
                .build(),
        )
    }
}
