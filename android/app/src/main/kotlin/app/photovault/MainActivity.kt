package app.photovault

import android.app.Activity
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.view.WindowManager
import android.webkit.MimeTypeMap
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.KeyStore
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.UUID
import java.util.concurrent.Executors
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

private const val PICK_MEDIA = 4101
private const val PICK_FILE = 4102
private const val SAVE_FILE = 4103
private const val DELETE_MEDIA = 4104
private const val STORE = "AndroidKeyStore"

class MainActivity : FlutterActivity() {
    private val worker = Executors.newSingleThreadExecutor()
    private var pending: MethodChannel.Result? = null
    private var savePath: String? = null
    private val deleteQueue = ArrayDeque<List<Pair<String, Uri>>>()
    private val deleted = mutableListOf<String>()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // No screenshots, and a blank card in the recent apps list.
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        CryptoBridge().register(flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.photovault/native")
            .setMethodCallHandler { call, result ->
                try {
                    handle(call, result)
                } catch (e: Exception) {
                    pending = null
                    result.error("native", e.message, null)
                }
            }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "deviceSecret" -> result.success(deviceSecret(call.argument<Boolean>("create")!!))
            "materialize" -> {
                val uri = Uri.parse(call.argument<String>("ref")!!)
                background(result) { copyIn(uri) }
            }
            "pickMedia" -> open(result, PICK_MEDIA, Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "*/*"
                putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("image/*", "video/*"))
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            })
            "pickFile" -> open(result, PICK_FILE, Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "*/*"
            })
            "saveFile" -> {
                if (!claim(result)) return
                savePath = call.argument<String>("path")!!
                val name = call.argument<String>("name")!!
                val mime = MimeTypeMap.getSingleton()
                    .getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase())
                startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = mime ?: "application/octet-stream"
                    putExtra(Intent.EXTRA_TITLE, name)
                }, SAVE_FILE)
            }
            "deleteOriginals" -> deleteOriginals(call.argument<List<Map<String, Any>>>("items")!!, result)
            "bioAvailable" -> result.success(biometricsAvailable())
            "bioStore" -> bioStore(call, result)
            "bioRead" -> bioRead(call, result)
            "bioClear" -> {
                prefs().edit().remove("bio_iv").remove("bio_data").commit()
                KeyStore.getInstance(STORE).apply { load(null) }.deleteEntry("pv_bio")
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun claim(result: MethodChannel.Result): Boolean {
        if (pending != null) {
            result.error("busy", "another window is open", null)
            return false
        }
        pending = result
        return true
    }

    private fun take(): MethodChannel.Result? = pending.also { pending = null }

    private fun open(result: MethodChannel.Result, code: Int, intent: Intent) {
        if (claim(result)) startActivityForResult(intent, code)
    }

    private fun background(result: MethodChannel.Result, work: () -> Any?) {
        worker.execute {
            try {
                val value = work()
                runOnUiThread { result.success(value) }
            } catch (e: Exception) {
                runOnUiThread { result.error("native", e.message, null) }
            }
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        val ok = resultCode == Activity.RESULT_OK
        when (requestCode) {
            PICK_MEDIA -> {
                val result = take() ?: return
                val uris = mutableListOf<Uri>()
                if (ok) {
                    val clip = data?.clipData
                    if (clip != null) {
                        for (i in 0 until clip.itemCount) uris.add(clip.getItemAt(i).uri)
                    } else {
                        data?.data?.let { uris.add(it) }
                    }
                }
                background(result) {
                    uris.map {
                        val video = contentResolver.getType(it)?.startsWith("video/") == true
                        mapOf("ref" to it.toString(), "name" to displayName(it), "video" to video)
                    }
                }
            }
            PICK_FILE -> {
                val result = take() ?: return
                val uri = data?.data
                if (!ok || uri == null) result.success(null) else background(result) { copyIn(uri) }
            }
            SAVE_FILE -> {
                val result = take() ?: return
                val uri = data?.data
                val path = savePath
                if (!ok || uri == null || path == null) {
                    result.success(false)
                } else {
                    background(result) { copyOut(File(path), uri) }
                }
            }
            DELETE_MEDIA -> {
                val batch = deleteQueue.removeFirstOrNull() ?: return
                if (ok) {
                    deleted.addAll(batch.map { it.first })
                    nextDelete()
                } else {
                    finishDelete()
                }
            }
            else -> super.onActivityResult(requestCode, resultCode, data)
        }
    }

    private fun displayName(uri: Uri): String =
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        } ?: "file"

    private fun reportedSize(uri: Uri): Long? =
        contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use {
            if (it.moveToFirst() && !it.isNull(0)) it.getLong(0) else null
        }

    private fun copyIn(uri: Uri): String {
        val folder = File(cacheDir, "pv/in").apply { mkdirs() }
        val file = File(folder, UUID.randomUUID().toString())
        val copied = contentResolver.openInputStream(uri)!!.use { input ->
            file.outputStream().use { input.copyTo(it) }
        }
        val size = reportedSize(uri)
        if (size != null && size != copied) {
            file.delete()
            throw IllegalStateException("incomplete copy")
        }
        return file.path
    }

    private fun copyOut(source: File, target: Uri): Boolean {
        try {
            val copied = contentResolver.openOutputStream(target, "wt")!!.use { output ->
                source.inputStream().use { it.copyTo(output) }
            }
            if (copied != source.length()) throw IllegalStateException("incomplete copy")
        } catch (e: Exception) {
            runCatching { DocumentsContract.deleteDocument(contentResolver, target) }
            throw e
        }
        return true
    }

    // Deleting originals

    private fun matches(uri: Uri, sha256: String, size: Long): Boolean {
        val digest = MessageDigest.getInstance("SHA-256")
        var total = 0L
        contentResolver.openInputStream(uri)?.use { input ->
            val buffer = ByteArray(1 shl 16)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
                total += read
            }
        } ?: return false
        return total == size && Base64.encodeToString(digest.digest(), Base64.NO_WRAP) == sha256
    }

    /** The gallery entry behind a picked document, or null when there is none. */
    private fun mediaUri(document: Uri): Uri? {
        val video = contentResolver.getType(document)?.startsWith("video/") == true
        val collection = if (video) {
            MediaStore.Video.Media.EXTERNAL_CONTENT_URI
        } else {
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        }
        val id = if (document.authority == "com.android.providers.media.documents") {
            val parts = DocumentsContract.getDocumentId(document).split(':')
            if (parts.size == 2 && (parts[0] == "image" || parts[0] == "video")) {
                parts[1].toLongOrNull()
            } else {
                null
            }
        } else if (Build.VERSION.SDK_INT >= 29) {
            runCatching { MediaStore.getMediaUri(this, document)?.let { ContentUris.parseId(it) } }
                .getOrNull()
        } else {
            null
        }
        return id?.let { ContentUris.withAppendedId(collection, it) }
    }

    /** Only the system's own delete window is used, which needs Android 11. */
    private fun deleteOriginals(items: List<Map<String, Any>>, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 30) {
            result.success(emptyList<String>())
            return
        }
        if (!claim(result)) return
        worker.execute {
            val ready = items.mapNotNull { item ->
                runCatching {
                    val ref = item["ref"] as String
                    val document = Uri.parse(ref)
                    // The original must still be what was copied.
                    val same = matches(document, item["sha256"] as String, (item["size"] as Number).toLong())
                    if (same) mediaUri(document)?.let { ref to it } else null
                }.getOrNull()
            }
            runOnUiThread {
                deleted.clear()
                deleteQueue.clear()
                ready.chunked(500).forEach { deleteQueue.add(it) }
                nextDelete()
            }
        }
    }

    private fun nextDelete() {
        val batch = deleteQueue.firstOrNull()
        if (batch == null || Build.VERSION.SDK_INT < 30) {
            finishDelete()
            return
        }
        try {
            val request = MediaStore.createDeleteRequest(contentResolver, batch.map { it.second })
            startIntentSenderForResult(request.intentSender, DELETE_MEDIA, null, 0, 0, 0)
        } catch (e: Exception) {
            finishDelete()
        }
    }

    private fun finishDelete() {
        deleteQueue.clear()
        take()?.success(deleted.toList())
    }

    // Keys

    private fun prefs() = getSharedPreferences("pv_secret", Context.MODE_PRIVATE)

    private fun keystoreKey(alias: String): SecretKey? =
        KeyStore.getInstance(STORE).apply { load(null) }.getKey(alias, null) as SecretKey?

    private fun newKey(alias: String, biometric: Boolean): SecretKey {
        val spec = KeyGenParameterSpec.Builder(
            alias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setUserAuthenticationRequired(biometric)
            .build()
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, STORE)
            .apply { init(spec) }
            .generateKey()
    }

    private fun gcm(mode: Int, key: SecretKey, iv: ByteArray? = null): Cipher =
        Cipher.getInstance("AES/GCM/NoPadding").apply {
            if (iv == null) init(mode, key) else init(mode, key, GCMParameterSpec(128, iv))
        }

    private fun stored(name: String): ByteArray? =
        prefs().getString(name, null)?.let { Base64.decode(it, Base64.NO_WRAP) }

    private fun save(name: String, iv: ByteArray, data: ByteArray) {
        val saved = prefs().edit()
            .putString("${name}_iv", Base64.encodeToString(iv, Base64.NO_WRAP))
            .putString("${name}_data", Base64.encodeToString(data, Base64.NO_WRAP))
            .commit()
        check(saved) { "could not save" }
    }

    /** A stored value that cannot be read is an error, never replaced. */
    private fun deviceSecret(create: Boolean): ByteArray? {
        val data = stored("device_data")
        if (data != null) {
            val key = checkNotNull(keystoreKey("pv_device")) { "device key is gone" }
            return gcm(Cipher.DECRYPT_MODE, key, stored("device_iv")).doFinal(data)
        }
        if (!create) return null
        val secret = ByteArray(32).also { SecureRandom().nextBytes(it) }
        val cipher = gcm(Cipher.ENCRYPT_MODE, keystoreKey("pv_device") ?: newKey("pv_device", false))
        save("device", cipher.iv, cipher.doFinal(secret))
        return secret
    }

    // Biometrics

    private fun biometricsAvailable(): Boolean = when {
        Build.VERSION.SDK_INT >= 30 -> getSystemService(BiometricManager::class.java)
            .canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG) ==
            BiometricManager.BIOMETRIC_SUCCESS
        Build.VERSION.SDK_INT == 29 -> @Suppress("DEPRECATION")
        (getSystemService(BiometricManager::class.java).canAuthenticate() ==
            BiometricManager.BIOMETRIC_SUCCESS)
        Build.VERSION.SDK_INT == 28 ->
            packageManager.hasSystemFeature("android.hardware.fingerprint")
        else -> false
    }

    private fun prompt(call: MethodCall, cipher: Cipher, done: (Cipher?) -> Unit) {
        if (Build.VERSION.SDK_INT < 28) return done(null)
        BiometricPrompt.Builder(this)
            .setTitle(call.argument<String>("title")!!)
            .setNegativeButton(call.argument<String>("cancel")!!, mainExecutor) { _, _ -> done(null) }
            .build()
            .authenticate(
                BiometricPrompt.CryptoObject(cipher),
                CancellationSignal(),
                mainExecutor,
                object : BiometricPrompt.AuthenticationCallback() {
                    override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                        done(result.cryptoObject?.cipher)
                    }

                    override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                        done(null)
                    }
                },
            )
    }

    private fun bioStore(call: MethodCall, result: MethodChannel.Result) {
        if (!biometricsAvailable()) return result.success(false)
        val secret = call.argument<ByteArray>("key")!!
        val cipher = gcm(Cipher.ENCRYPT_MODE, newKey("pv_bio", true))
        if (!claim(result)) return
        prompt(call, cipher) { ready ->
            val reply = take() ?: return@prompt
            val stored = ready != null && runCatching { save("bio", ready.iv, ready.doFinal(secret)) }.isSuccess
            reply.success(stored)
        }
    }

    private fun bioRead(call: MethodCall, result: MethodChannel.Result) {
        val data = stored("bio_data") ?: return result.success(null)
        // Enrolling a new fingerprint or face invalidates the key.
        val cipher = runCatching {
            gcm(Cipher.DECRYPT_MODE, keystoreKey("pv_bio")!!, stored("bio_iv"))
        }.getOrNull() ?: return result.success(null)
        if (!claim(result)) return
        prompt(call, cipher) { ready ->
            val reply = take() ?: return@prompt
            reply.success(ready?.let { runCatching { it.doFinal(data) }.getOrNull() })
        }
    }
}
