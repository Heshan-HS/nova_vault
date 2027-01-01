package com.novavault.novavault_flutter

import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import java.security.UnrecoverableKeyException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Locks the vault key with a key that never leaves the Android Keystore. */
object DeviceKeys {
    class Lost : Exception()

    private const val STORE = "AndroidKeyStore"
    private const val CIPHER = "AES/GCM/NoPadding"

    /** The system accepts the key for this long after a fingerprint, pattern or PIN. */
    private const val SECONDS = 20

    private fun name(askUser: Boolean) = if (askUser) "novavault.user" else "novavault.device"
    private fun store() = KeyStore.getInstance(STORE).apply { load(null) }

    private fun create(askUser: Boolean): SecretKey {
        val spec = KeyGenParameterSpec.Builder(
            name(askUser), KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
        if (askUser) {
            spec.setUserAuthenticationRequired(true)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                spec.setUserAuthenticationParameters(
                    SECONDS, KeyProperties.AUTH_BIOMETRIC_STRONG or KeyProperties.AUTH_DEVICE_CREDENTIAL
                )
            } else {
                @Suppress("DEPRECATION")
                spec.setUserAuthenticationValidityDurationSeconds(SECONDS)
            }
        }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, STORE)
            .apply { init(spec.build()) }.generateKey()
    }

    fun lock(key: ByteArray, askUser: Boolean): String {
        val cipher = Cipher.getInstance(CIPHER)
        val saved = try {
            store().getKey(name(askUser), null) as? SecretKey
        } catch (_: UnrecoverableKeyException) {
            null
        }
        try {
            cipher.init(Cipher.ENCRYPT_MODE, saved ?: create(askUser))
        } catch (_: KeyPermanentlyInvalidatedException) {
            store().deleteEntry(name(askUser))
            cipher.init(Cipher.ENCRYPT_MODE, create(askUser))
        }
        return Base64.encodeToString(cipher.iv + cipher.doFinal(key), Base64.NO_WRAP)
    }

    fun unlock(box: String, askUser: Boolean): ByteArray {
        val bytes = Base64.decode(box, Base64.NO_WRAP)
        try {
            val saved = store().getKey(name(askUser), null) as? SecretKey ?: throw Lost()
            val cipher = Cipher.getInstance(CIPHER)
            cipher.init(Cipher.DECRYPT_MODE, saved, GCMParameterSpec(128, bytes, 0, 12))
            return cipher.doFinal(bytes, 12, bytes.size - 12)
        } catch (_: KeyPermanentlyInvalidatedException) {
            throw Lost()
        } catch (_: UnrecoverableKeyException) {
            throw Lost()
        }
    }
}
