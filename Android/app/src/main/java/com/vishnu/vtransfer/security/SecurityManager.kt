package com.vishnu.vtransfer.security

import java.security.MessageDigest
import java.security.SecureRandom

object SecurityManager {
    private val random = SecureRandom()

    fun generatePairingPin(): String {
        val pin = random.nextInt(900_000) + 100_000
        return pin.toString()
    }

    fun verifyPairingPin(expectedPin: String, receivedPin: String): Boolean {
        return expectedPin.trim() == receivedPin.trim()
    }

    fun computeSHA256(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val hash = digest.digest(bytes)
        return hash.joinToString("") { "%02x".format(it) }
    }
}
