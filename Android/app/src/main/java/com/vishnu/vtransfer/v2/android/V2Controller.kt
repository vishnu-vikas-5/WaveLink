package com.vishnu.vtransfer.v2.android

import android.content.Context
import android.net.Uri
import android.os.Environment
import android.provider.OpenableColumns
import com.vishnu.vtransfer.service.TransferForegroundService
import com.vishnu.vtransfer.speedtest.WifiLinkInfo
import com.vishnu.vtransfer.v2.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.net.ConnectException
import java.net.NoRouteToHostException
import java.net.SocketTimeoutException
import java.security.SecureRandom
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit

/** Something the UI must show or ask. Only one at a time. */
sealed class V2Prompt {
    /** Receiver: show this PIN so the other device's user can type it. */
    data class ShowPin(val pin: String) : V2Prompt()
    /** Both sides: do the codes match? */
    data class ConfirmCode(val peerName: String, val code: String, val answer: CompletableFuture<Boolean>) : V2Prompt()
    /** Sender: type the PIN shown on the other device. */
    data class EnterPin(val peerName: String, val answer: CompletableFuture<String?>) : V2Prompt()
    /** Receiver: accept this transfer? */
    /** Browser page: may this browser connect? */
    data class ApproveBrowser(val what: String, val answer: CompletableFuture<Boolean>) : V2Prompt()
    data class AcceptOffer(val peerName: String, val files: Int, val totalBytes: Long, val freeBytes: Long, val answer: CompletableFuture<Boolean>) : V2Prompt()
}

interface V2Listener {
    fun onV2Progress(id: String, name: String, incoming: Boolean, done: Long, total: Long, bytesPerSec: Double)
    fun onV2Finished(id: String, name: String, incoming: Boolean, ok: Boolean, message: String?)
}

/** Owns this phone's v2 receiver, trust store and sender; drives prompts and keeps the phone awake. */
class V2Controller(private val context: Context, deviceId: String, deviceName: String) {
    companion object {
        const val V2_PORT = 52343
        const val V1_PORT = 52341
        const val CANCELLED = "Cancelled."
        const val CANCELLED_BY_OTHER = "The other device cancelled the transfer."
    }

    /** Transfers the user asked to stop, by id. Read from transfer threads. */
    private val cancels = java.util.concurrent.ConcurrentHashMap<String, java.util.concurrent.atomic.AtomicBoolean>()
    fun cancel(id: String) {
        if (id.startsWith("web-")) {
            // An iPhone (browser page) upload: the page server deletes what arrived and tells the page.
            val name = id.removePrefix("web-")
            Thread { web?.cancelUpload(name) }.start()
            listener?.onV2Finished(id, name, true, false, CANCELLED)
            return
        }
        cancels.getOrPut(id) { java.util.concurrent.atomic.AtomicBoolean() }.set(true)
    }

    private val stateDir = File(context.filesDir, "v2").apply { mkdirs() }
    private val trust = TrustStore(File(stateDir, "trusted.json"))
    private val identity: TlsIdentity by lazy { AndroidIdentity.loadOrCreate(deviceName) }
    private val me = Hello(deviceId = deviceId, deviceName = deviceName, deviceType = "android")
    private var receiver: Receiver? = null
    private var pin: String = newPin()
    private var busyCount = 0
    var listener: V2Listener? = null

    private val _prompt = MutableStateFlow<V2Prompt?>(null)
    val prompt: StateFlow<V2Prompt?> = _prompt.asStateFlow()
    private val _notice = MutableStateFlow<String?>(null)
    /** One-line warnings and errors for the UI (2.4 GHz, no space, isolated network...). */
    val notice: StateFlow<String?> = _notice.asStateFlow()

    val downloadsDir: File
        get() = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS), "Wavelink").apply { mkdirs() }

    fun clearNotice() { _notice.value = null }
    fun trustedDevices() = trust.list()
    fun forget(fp: String) = trust.remove(fp)

    private fun newPin(): String = "%06d".format(SecureRandom().nextInt(1_000_000))

    /** Shows the PIN on screen so another device can pair with this one. */
    fun showPairingPin() { pin = newPin(); _prompt.value = V2Prompt.ShowPin(pin) }
    fun dismissPrompt() { _prompt.value = null }

    private fun <T> ask(p: V2Prompt, f: CompletableFuture<T>, timeoutS: Long, default: T): T {
        _prompt.value = p
        return try { f.get(timeoutS, TimeUnit.SECONDS) } catch (e: Exception) { default } finally {
            if (_prompt.value === p) _prompt.value = null
        }
    }

    private fun busy(on: Boolean) = synchronized(this) {
        busyCount += if (on) 1 else -1
        try {
            if (on && busyCount == 1) TransferForegroundService.startService(context, "WaveLink transfer in progress")
            if (!on && busyCount == 0) TransferForegroundService.stopService(context)
        } catch (_: Exception) {
            // Android 12+ refuses to start a foreground service from the background; the transfer
            // still runs, but the system may pause it. The UI tells users to keep WaveLink open.
        }
    }

    fun start() {
        if (receiver != null) return
        val hooks = object : ReceiverHooks {
            override fun currentPin() = pin
            override fun confirmPairing(peerName: String, code: String): Boolean {
                val f = CompletableFuture<Boolean>()
                return ask(V2Prompt.ConfirmCode(peerName, Sas.display(code), f), f, 120, false)
            }
            override fun acceptOffer(peerName: String, offer: Offer): Boolean {
                val f = CompletableFuture<Boolean>()
                return ask(V2Prompt.AcceptOffer(peerName, offer.files.size, offer.totalSize, Space.free(downloadsDir), f), f, 120, false)
            }
            private var startNs = 0L
            private var startBytes = 0L
            override fun onProgress(transferId: String, received: Long, total: Long) {
                if (startNs == 0L) { startNs = System.nanoTime(); startBytes = received }
                val el = (System.nanoTime() - startNs) / 1e9
                listener?.onV2Progress(transferId, "Incoming transfer", true, received, total, if (el > 0) (received - startBytes) / el else 0.0)
            }
            override fun onFileSaved(transferId: String, file: File) {
                startNs = 0L
                listener?.onV2Finished(transferId, file.name, true, true, null)
                TransferForegroundService.showCompletionNotification(context, "File received", "Saved and verified in Downloads/Wavelink", true)
            }
            override fun onProblem(transferId: String, message: String) {
                startNs = 0L
                _notice.value = message
                listener?.onV2Finished(transferId, "Incoming transfer", true, false, message)
            }
            override fun shouldCancel(transferId: String): Boolean {
                if (cancels[transferId]?.get() != true) return false
                cancels.remove(transferId)
                startNs = 0L
                listener?.onV2Finished(transferId, "Incoming transfer", true, false, CANCELLED)
                return true
            }
            override fun onBusy(busy: Boolean) = busy(busy)
        }
        try {
            receiver = Receiver(downloadsDir, me, identity, trust, hooks, AndroidPreallocator).also { it.start(V2_PORT) }
        } catch (e: Exception) {
            _notice.value = "WaveLink could not start its secure receiver, so this phone can only use the older, unencrypted mode."
        }
    }

    fun stop() { receiver?.stop(); receiver = null; web?.stop(); web = null }

    // ---- Browser page (iPhone or any browser), port 52345, plain HTTP ----

    private var web: WebServer? = null
    private val _webShared = MutableStateFlow<List<String>>(emptyList())
    /** Names of files the browser page currently offers. */
    val webShared: StateFlow<List<String>> = _webShared.asStateFlow()

    private fun startWeb() {
        if (web != null) return
        val hooks = object : WebHooks {
            override fun approveBrowser(what: String): Boolean {
                val f = CompletableFuture<Boolean>()
                return ask(V2Prompt.ApproveBrowser(what, f), f, 120, false)
            }
            override fun onUploadProgress(name: String, received: Long, total: Long) {
                listener?.onV2Progress("web-$name", name, true, received, total, 0.0)
            }
            override fun onUploadSaved(file: File) {
                listener?.onV2Finished("web-${file.name}", file.name, true, true, null)
                TransferForegroundService.showCompletionNotification(context, "File received", "Saved and verified in Downloads/Wavelink", true)
            }
            override fun onProblem(message: String) { _notice.value = message }
        }
        val asset = { name: String -> try { context.assets.open("webpage/$name").use { it.readBytes() } } catch (e: IOException) { null } }
        try {
            web = WebServer(me.deviceName, downloadsDir, hooks, asset, AndroidPreallocator).also { it.start() }
        } catch (e: Exception) {
            _notice.value = "WaveLink could not start the browser page. Another app may be using port ${WebServer.PORT}."
        }
    }

    /** A new one-time link for the QR code (valid 10 minutes, one browser). Null if the page could not start. */
    /** [lanIp] is only a fallback: the address comes from [com.vishnu.vtransfer.networking.LocalIPAddress.browserHost],
     *  which also covers this phone's own hotspot and IPv6-only iPhone hotspots. */
    fun newBrowserLink(lanIp: String): String? {
        startWeb()
        val host = com.vishnu.vtransfer.networking.LocalIPAddress.browserHost() ?: lanIp
        return web?.newToken(host)
    }

    /** Offers these files on the browser page. */
    fun shareWithBrowser(uris: List<Uri>) {
        startWeb()
        val w = web ?: return
        uris.forEach { uri ->
            try {
                try { context.contentResolver.takePersistableUriPermission(uri, android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION) } catch (_: SecurityException) {}
                var name = "file"; var size = -1L
                context.contentResolver.query(uri, null, null, null, null)?.use { c ->
                    if (c.moveToFirst()) {
                        c.getColumnIndex(OpenableColumns.DISPLAY_NAME).takeIf { it >= 0 }?.let { name = c.getString(it) ?: name }
                        c.getColumnIndex(OpenableColumns.SIZE).takeIf { it >= 0 }?.let { if (!c.isNull(it)) size = c.getLong(it) }
                    }
                }
                if (size < 0) context.contentResolver.openFileDescriptor(uri, "r")?.use { size = it.statSize }
                if (size < 0) throw IOException("unknown size")
                w.shareSource(name, size) {
                    // Closing the channel closes the stream, and AutoCloseInputStream closes the descriptor.
                    val pfd = context.contentResolver.openFileDescriptor(uri, "r") ?: throw IOException("gone")
                    android.os.ParcelFileDescriptor.AutoCloseInputStream(pfd).channel
                }
            } catch (e: Exception) {
                _notice.value = "WaveLink could not open one of the selected files."
            }
        }
        _webShared.value = w.shared().map { it.name }
    }

    /** Stops offering files and signs out every browser. The page keeps running for new QR codes. */
    fun stopBrowserSharing() { web?.stopSharing(); _webShared.value = emptyList() }

    private fun uriSource(uri: Uri): Source {
        var name = "file"
        var size = -1L
        var modified = 0L
        context.contentResolver.query(uri, null, null, null, null)?.use { c ->
            if (c.moveToFirst()) {
                c.getColumnIndex(OpenableColumns.DISPLAY_NAME).takeIf { it >= 0 }?.let { name = c.getString(it) ?: name }
                c.getColumnIndex(OpenableColumns.SIZE).takeIf { it >= 0 }?.let { if (!c.isNull(it)) size = c.getLong(it) }
                c.getColumnIndex(android.provider.DocumentsContract.Document.COLUMN_LAST_MODIFIED).takeIf { it >= 0 }
                    ?.let { if (!c.isNull(it)) modified = c.getLong(it) / 1000 }
            }
        }
        val pfd = context.contentResolver.openFileDescriptor(uri, "r") ?: throw IOException("could not open the file")
        if (size < 0) size = pfd.statSize
        val channel = FileInputStream(pfd.fileDescriptor).channel
        return ChannelSource(name, size, modified, channel)
    }

    /**
     * Sends with v2 if the peer supports it. Returns false (and sends nothing) if the peer is an
     * old v1 app, so the caller can use the v1 path. Blocking; call from a background thread.
     */
    fun trySendV2(uris: List<Uri>, host: String, advertisedV2Port: Int?, peerName: String): Boolean {
        val link = WifiLinkInfo.current(context)
        if (link.band == "2.4 GHz") {
            _notice.value = "This phone is on 2.4 GHz Wi-Fi, which is usually too slow for big files. Switch to a 5 GHz network if you can."
        }
        val port = advertisedV2Port ?: try {
            V1Probe.probe(host, V1_PORT, me, V2_PORT)
        } catch (e: IOException) {
            _notice.value = isolationHint(e)
            return true // nothing more to try; the v1 path would fail the same way
        } ?: return false

        val sources = try { uris.map { uriSource(it) } } catch (e: Exception) {
            _notice.value = "WaveLink could not open the selected file."
            return true
        }
        val total = sources.sumOf { it.size }
        val label = if (sources.size == 1) sources[0].name else "${sources.size} files"
        val tid = Sender.newTransferId()
        val sender = Sender(identity, trust)
        val startNs = System.nanoTime()
        val hooks = object : SenderHooks {
            override fun confirmPairing(peerName: String, code: String): Boolean {
                val f = CompletableFuture<Boolean>()
                return ask(V2Prompt.ConfirmCode(peerName, Sas.display(code), f), f, 120, false)
            }
            override fun onProgress(durable: Long, total: Long) {
                val el = (System.nanoTime() - startNs) / 1e9
                listener?.onV2Progress(tid, label, false, durable, total, if (el > 0) durable / el else 0.0)
            }
        }
        busy(true)
        try {
            val flag = java.util.concurrent.atomic.AtomicBoolean(false)
            cancels[tid] = flag
            var opts = SendOptions(me, transferId = tid, cancel = flag)
            while (true) {
                try {
                    sender.sendWithRetry(host, port, sources, opts, hooks, attempts = 30, pauseMs = 2000)
                    listener?.onV2Finished(tid, label, false, true, null)
                    return true
                } catch (e: PairingException) {
                    if (opts.pin != null || e.message?.startsWith("Pairing needed") != true) throw e
                    val f = CompletableFuture<String?>()
                    val typed = ask(V2Prompt.EnterPin(peerName, f), f, 300, null) ?: throw PairingException("Pairing cancelled.")
                    opts = opts.copy(pin = typed.filter { it.isDigit() })
                }
            }
        } catch (e: CancelledException) {
            val mine = cancels[tid]?.get() == true
            if (mine) listener?.onV2Finished(tid, label, false, false, CANCELLED) else finish(tid, label, CANCELLED_BY_OTHER)
        } catch (e: NoSpaceException) {
            finish(tid, label, e.message)
        } catch (e: RefusedException) {
            finish(tid, label, e.message ?: "The other device refused the transfer.")
        } catch (e: PairingException) {
            finish(tid, label, e.message)
        } catch (e: IOException) {
            finish(tid, label, "The transfer stopped: the connection kept dropping. Send again to continue where it stopped.")
        } finally {
            cancels.remove(tid)
            busy(false)
        }
        return true
    }

    private fun finish(tid: String, label: String, msg: String?) {
        _notice.value = msg
        listener?.onV2Finished(tid, label, false, false, msg)
    }

    private fun isolationHint(e: IOException): String = when (e) {
        is SocketTimeoutException, is NoRouteToHostException, is ConnectException ->
            "Your devices can see each other but cannot connect. The Wi-Fi may be a guest network or have client isolation turned on; try a home network or a phone hotspot."
        else -> "Could not reach the other device."
    }
}
