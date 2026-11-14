package com.blueparticlestudios.pasiphae.core.link

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.security.keystore.StrongBoxUnavailableException
import android.util.Base64
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.Signature
import java.security.spec.ECGenParameterSpec

/**
 * The phone's identity toward the relay: a P-256 key generated inside Android
 * Keystore (StrongBox when the phone has it). The private key never leaves the
 * secure hardware, so there's no secret on disk to steal.
 */
object DeviceKey {
    private const val ALIAS = "pasiphae-device"
    private const val STORE = "AndroidKeyStore"

    private fun keyStore() = KeyStore.getInstance(STORE).apply { load(null) }

    @Synchronized
    fun ensure() {
        if (keyStore().containsAlias(ALIAS)) return
        try {
            generate(strongBox = true)
        } catch (e: StrongBoxUnavailableException) {
            generate(strongBox = false)
        } catch (e: java.security.ProviderException) {
            generate(strongBox = false)
        }
    }

    private fun generate(strongBox: Boolean) {
        val spec = KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_SIGN)
            .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
            .setDigests(KeyProperties.DIGEST_SHA256)
            .setIsStrongBoxBacked(strongBox)
            .build()
        KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, STORE).apply { initialize(spec) }.generateKeyPair()
    }

    /** X.509 SubjectPublicKeyInfo, base64: what the relay stores at pairing. */
    fun publicKeyB64(): String {
        ensure()
        val cert = keyStore().getCertificate(ALIAS)
        return Base64.encodeToString(cert.publicKey.encoded, Base64.NO_WRAP)
    }

    /** DER ECDSA-SHA256 signature over [message], base64. */
    fun sign(message: String): String {
        val key = keyStore().getKey(ALIAS, null) as PrivateKey
        val sig = Signature.getInstance("SHA256withECDSA").apply {
            initSign(key)
            update(message.toByteArray(Charsets.UTF_8))
        }.sign()
        return Base64.encodeToString(sig, Base64.NO_WRAP)
    }

    /** New identity (used when re-pairing with a different relay). */
    @Synchronized
    fun reset() {
        keyStore().deleteEntry(ALIAS)
    }
}
