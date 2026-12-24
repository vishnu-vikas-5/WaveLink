package com.vishnu.vtransfer.v2.android

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import com.vishnu.vtransfer.v2.TlsIdentity
import java.math.BigInteger
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.spec.ECGenParameterSpec
import java.util.Calendar
import javax.net.ssl.KeyManagerFactory
import javax.security.auth.x500.X500Principal

/**
 * This phone's long-term v2 identity: an ECDSA P-256 key in the Android Keystore (never leaves
 * the secure hardware where available) with the self-signed certificate Keystore creates for it.
 */
object AndroidIdentity {
    private const val ALIAS = "wavelink-v2-identity"

    fun loadOrCreate(deviceName: String): TlsIdentity {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        if (!ks.containsAlias(ALIAS)) {
            val start = Calendar.getInstance().apply { add(Calendar.DAY_OF_YEAR, -1) }.time
            val end = Calendar.getInstance().apply { add(Calendar.YEAR, 100) }.time
            val spec = KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_SIGN or KeyProperties.PURPOSE_VERIFY)
                .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
                .setDigests(KeyProperties.DIGEST_SHA256, KeyProperties.DIGEST_NONE)
                .setCertificateSubject(X500Principal("CN=WaveLink ${deviceName.replace(Regex("[,=+<>#;\"\\\\]"), " ")}"))
                .setCertificateSerialNumber(BigInteger.valueOf(System.currentTimeMillis()))
                .setCertificateNotBefore(start)
                .setCertificateNotAfter(end)
                .build()
            KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, "AndroidKeyStore").apply { initialize(spec); generateKeyPair() }
        }
        val kmf = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply { init(ks, null) }
        return TlsIdentity(kmf.keyManagers, ks.getCertificate(ALIAS).encoded)
    }
}
