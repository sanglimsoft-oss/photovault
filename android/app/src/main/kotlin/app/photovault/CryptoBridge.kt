package app.photovault

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.MessageDigest
import java.util.concurrent.Executors
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * SHA-256, PBKDF2 and HKDF on the system's MessageDigest and Mac. AES-GCM goes
 * through cryptography_flutter, which uses javax.crypto.Cipher.
 */
class CryptoBridge {
    private val worker = Executors.newSingleThreadExecutor()
    private val hashes = mutableMapOf<Int, MessageDigest>()
    private var lastHash = 0

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, "app.photovault/crypto").setMethodCallHandler { call, result ->
            try {
                handle(call, result)
            } catch (e: Exception) {
                result.error("crypto", e.message, null)
            }
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        fun bytes(name: String) = call.argument<ByteArray>(name)!!
        fun int(name: String) = call.argument<Int>(name)!!
        when (call.method) {
            "sha256" -> result.success(sha256().digest(bytes("data")))
            "hashStart" -> {
                hashes[++lastHash] = sha256()
                result.success(lastHash)
            }
            "hashUpdate" -> {
                hashes.getValue(int("id")).update(bytes("data"))
                result.success(null)
            }
            "hashFinish" -> result.success(hashes.remove(int("id"))!!.digest())
            "hkdf" -> result.success(hkdf(bytes("key"), bytes("salt"), bytes("info"), int("length")))
            "pbkdf2" -> {
                val password = bytes("password")
                val salt = bytes("salt")
                val iterations = int("iterations")
                val length = int("length")
                // Slow on purpose, so not on the main thread.
                worker.execute {
                    val key = runCatching { pbkdf2(password, salt, iterations, length) }
                    Handler(Looper.getMainLooper()).post {
                        key.fold(
                            { result.success(it) },
                            { result.error("crypto", it.message, null) },
                        )
                    }
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun sha256() = MessageDigest.getInstance("SHA-256")

    // HMAC pads its key with zeros, so one zero byte is the empty key.
    private fun hmac(key: ByteArray): Mac = Mac.getInstance("HmacSHA256").apply {
        init(SecretKeySpec(if (key.isEmpty()) ByteArray(1) else key, "HmacSHA256"))
    }

    /**
     * RFC 8018 over the password's bytes. SecretKeyFactory has no HMAC-SHA256
     * before Android 8 and takes characters instead of bytes.
     */
    private fun pbkdf2(password: ByteArray, salt: ByteArray, iterations: Int, length: Int): ByteArray {
        val mac = hmac(password)
        val out = ByteArray(length)
        var block = 1
        var done = 0
        while (done < length) {
            mac.update(salt)
            mac.update(byteArrayOf((block ushr 24).toByte(), (block ushr 16).toByte(), (block ushr 8).toByte(), block.toByte()))
            var u = mac.doFinal()
            val t = u.copyOf()
            repeat(iterations - 1) {
                u = mac.doFinal(u)
                for (i in t.indices) t[i] = (t[i].toInt() xor u[i].toInt()).toByte()
            }
            t.copyInto(out, done, 0, minOf(t.size, length - done))
            done += t.size
            block++
        }
        return out
    }

    /** RFC 5869. */
    private fun hkdf(key: ByteArray, salt: ByteArray, info: ByteArray, length: Int): ByteArray {
        val mac = hmac(hmac(salt).doFinal(key))
        val out = ByteArray(length)
        var t = ByteArray(0)
        var block = 1
        var done = 0
        while (done < length) {
            mac.update(t)
            mac.update(info)
            mac.update(block.toByte())
            t = mac.doFinal()
            t.copyInto(out, done, 0, minOf(t.size, length - done))
            done += t.size
            block++
        }
        return out
    }
}
