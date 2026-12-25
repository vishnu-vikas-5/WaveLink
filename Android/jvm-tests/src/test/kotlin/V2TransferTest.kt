import com.vishnu.vtransfer.v2.*
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.security.KeyStore
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong
import javax.net.ssl.KeyManagerFactory

const val PIN = "111222"
const val MIB = 1024L * 1024

/** A self-signed ECDSA P-256 identity made with keytool (Android uses the Android Keystore instead). */
fun testIdentity(dir: File, name: String): TlsIdentity {
    val ks = File(dir, "$name.p12")
    val p = ProcessBuilder(
        "keytool", "-genkeypair", "-alias", "wl", "-keyalg", "EC", "-groupname", "secp256r1", "-sigalg", "SHA256withECDSA",
        "-dname", "CN=WaveLink $name", "-validity", "3650", "-storetype", "PKCS12", "-keystore", ks.path,
        "-storepass", "changeit", "-keypass", "changeit"
    ).redirectErrorStream(true).start()
    assertTrue(p.waitFor(60, TimeUnit.SECONDS) && p.exitValue() == 0)
    val store = KeyStore.getInstance("PKCS12").apply { ks.inputStream().use { load(it, "changeit".toCharArray()) } }
    val kmf = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply { init(store, "changeit".toCharArray()) }
    return TlsIdentity(kmf.keyManagers, store.getCertificate("wl").encoded)
}

object AutoHooks : ReceiverHooks {
    override fun currentPin() = PIN
    override fun confirmPairing(peerName: String, code: String) = true
    override fun acceptOffer(peerName: String, offer: Offer) = true
}

class TxHooks(val acked: AtomicLong = AtomicLong()) : SenderHooks {
    override fun confirmPairing(peerName: String, code: String) = true
    override fun onProgress(durable: Long, total: Long) = acked.set(durable)
}

fun tmp(): File = Files.createTempDirectory("wl").toFile()

class Peer(val dir: File = tmp(), name: String) {
    val id = testIdentity(dir, name)
    val trust = TrustStore(File(dir, "trust.json"))
    val hello = Hello(deviceId = "$name-device", deviceName = name, deviceType = "android")
}

fun startReceiver(inDir: File, p: Peer = Peer(name = "rx")): Pair<Receiver, Int> {
    val r = Receiver(inDir, p.hello, p.id, p.trust, AutoHooks)
    return r to r.start(0, bindAll = false)
}

fun assertReceived(dir: File, src: Source) {
    assertEquals(listOf(src.name), dir.list()!!.sorted())
    assertEquals(Sender(testIdentityCache, TrustStore(File(tmp(), "x"))).hashSource(src),
        Sender(testIdentityCache, TrustStore(File(tmp(), "x"))).hashSource(FileSource(File(dir, src.name))))
}

val testIdentityCache by lazy { testIdentity(tmp(), "hash") }

class V2TransferTest {
    @Test fun fullTransferAndPairingMemory() {
        val inDir = tmp()
        val (rx, port) = startReceiver(inDir)
        val tx = Peer(name = "tx")
        val src = GeneratedSource("a.bin", 9 * MIB + 333, 1)
        try {
            Sender(tx.id, tx.trust).send("127.0.0.1", port, listOf(src), SendOptions(tx.hello, pin = null), TxHooks())
            fail("must ask for a PIN first")
        } catch (e: PairingException) {}
        Sender(tx.id, tx.trust).send("127.0.0.1", port, listOf(src), SendOptions(tx.hello, pin = PIN), TxHooks())
        assertReceived(inDir, src)
        File(inDir, "a.bin").delete()
        // Now trusted: no PIN.
        Sender(tx.id, tx.trust).send("127.0.0.1", port, listOf(src), SendOptions(tx.hello), TxHooks())
        assertReceived(inDir, src)
        rx.stop()
    }

    @Test fun resumeAt30_60_95() {
        for (pct in listOf(30L, 60L, 95L)) {
            val inDir = tmp()
            val (rx, port) = startReceiver(inDir)
            val tx = Peer(name = "tx")
            val size = 96 * MIB + 5
            val src = GeneratedSource("big.bin", size, 2)
            val tid = Sender.newTransferId()
            try {
                Sender(tx.id, tx.trust).send("127.0.0.1", port, listOf(src), SendOptions(tx.hello, pin = PIN, transferId = tid, abortAfterBytes = size * pct / 100), TxHooks())
                fail("should be cut off")
            } catch (e: IOException) {}
            Thread.sleep(300)
            val st = Sender(tx.id, tx.trust).send("127.0.0.1", port, listOf(src), SendOptions(tx.hello, transferId = tid), TxHooks())
            assertTrue("$pct%: must resume", st.skippedBytes > 0)
            println("kotlin $pct%: skipped ${st.skippedBytes} of $size")
            assertReceived(inDir, src)
            rx.stop()
        }
    }

    @Test fun corruptChunkResent() {
        val inDir = tmp()
        val (rx, port) = startReceiver(inDir)
        val tx = Peer(name = "tx")
        val src = GeneratedSource("c.bin", 12 * MIB, 3)
        val st = Sender(tx.id, tx.trust).send("127.0.0.1", port, listOf(src), SendOptions(tx.hello, pin = PIN, corruptChunk = 4), TxHooks())
        assertEquals(1, st.nacks)
        assertEquals(1, st.resentChunks)
        assertReceived(inDir, src)
        rx.stop()
    }

    @Test fun noSpaceRefusedUpFront() {
        val mnt = tmp()
        val ok = ProcessBuilder("mount", "-t", "tmpfs", "-o", "size=32m", "tmpfs", mnt.path).start().waitFor() == 0
        assumeTrue("needs root to mount tmpfs", ok)
        try {
            val (rx, port) = startReceiver(mnt)
            val tx = Peer(name = "tx")
            try {
                Sender(tx.id, tx.trust).send("127.0.0.1", port, listOf(GeneratedSource("h.bin", 64 * MIB, 4)), SendOptions(tx.hello, pin = PIN), TxHooks())
                fail("expected no space")
            } catch (e: NoSpaceException) {
                assertTrue(e.needed > e.free)
            }
            assertEquals(emptyList<String>(), mnt.list()!!.toList())
            rx.stop()
        } finally {
            ProcessBuilder("umount", mnt.path).start().waitFor()
        }
    }
}

/** Kotlin against the Rust reference, both directions. */
class V2InteropTest {
    private val cli = File(System.getProperty("wavelink.rustcli"))

    @Test fun kotlinSenderToRustReceiver() {
        assumeTrue("build Windows/core first (cargo build --release)", cli.canExecute())
        val base = tmp()
        val inDir = File(base, "in")
        val port = freePort()
        val proc = ProcessBuilder(cli.path, "receive", "--dir", inDir.path, "--state", File(base, "state").path, "--port", "$port", "--pin", PIN)
            .redirectErrorStream(true).redirectOutput(File(base, "rx.log")).start()
        try {
            Thread.sleep(500)
            val tx = Peer(name = "tx")
            val src = GeneratedSource("k2r.bin", 40 * MIB + 17, 5)
            val st = Sender(tx.id, tx.trust).send("127.0.0.1", port, listOf(src), SendOptions(tx.hello, pin = PIN, corruptChunk = 2), TxHooks())
            assertEquals(1, st.nacks)
            Thread.sleep(200)
            assertReceived(inDir, src)
        } finally { proc.destroy() }
    }

    @Test fun rustSenderToKotlinReceiver() {
        assumeTrue("build Windows/core first (cargo build --release)", cli.canExecute())
        val base = tmp()
        val inDir = File(base, "in")
        val (rx, port) = startReceiver(inDir)
        val out = File(base, "tx.log")
        // First attempt is cut at 50%, the CLI retries and resumes.
        val p = ProcessBuilder(cli.path, "send", "--host", "127.0.0.1", "--port", "$port", "--state", File(base, "txstate").path,
            "--generate", "60000000", "--pin", PIN, "--abort-after", "30000000", "--retries", "5", "--corrupt-chunk", "3")
            .redirectErrorStream(true).redirectOutput(out).start()
        assertTrue(p.waitFor(120, TimeUnit.SECONDS))
        val log = out.readText()
        assertEquals(log, 0, p.exitValue())
        val done = log.lines().first { it.startsWith("done ") }
        println("rust -> kotlin: $done")
        assertTrue(done, Regex("skipped=(\\d+)").find(done)!!.groupValues[1].toLong() > 0)
        val hashP = ProcessBuilder(cli.path, "hash-generated", "60000000").start()
        val want = hashP.inputStream.bufferedReader().readText().trim()
        val got = Sender(testIdentityCache, TrustStore(File(tmp(), "x"))).hashSource(FileSource(File(inDir, "generated.bin")))
        assertEquals(want, got)
        rx.stop()
    }

    @Test fun senderCancelDeletesPartialFiles() {
        val inDir = tmp()
        val (rx, port) = startReceiver(inDir)
        val tx = Peer(name = "tx")
        val flag = java.util.concurrent.atomic.AtomicBoolean(false)
        val hooks = object : SenderHooks {
            override fun confirmPairing(peerName: String, code: String) = true
            override fun onProgress(durable: Long, total: Long) { if (durable >= 32 * MIB) flag.set(true) }
        }
        try {
            Sender(tx.id, tx.trust).sendWithRetry("127.0.0.1", port, listOf(GeneratedSource("c.bin", 200 * MIB, 4)),
                SendOptions(tx.hello, pin = PIN, cancel = flag), hooks, attempts = 3, pauseMs = 100)
            fail("must stop")
        } catch (e: CancelledException) {}
        repeat(50) { if (inDir.list()!!.isNotEmpty()) Thread.sleep(100) }
        assertEquals(emptyList<String>(), inDir.list()!!.sorted())
        rx.stop()
    }

    @Test fun receiverCancelStopsSenderAndDeletesPartialFiles() {
        val inDir = tmp()
        val p = Peer(name = "rx")
        val seen = AtomicLong()
        val hooks = object : ReceiverHooks by AutoHooks {
            override fun onProgress(transferId: String, received: Long, total: Long) = seen.set(received)
            override fun shouldCancel(transferId: String) = seen.get() >= 32 * MIB
        }
        val r = Receiver(inDir, p.hello, p.id, p.trust, hooks)
        val port = r.start(0, bindAll = false)
        val tx = Peer(name = "tx")
        try {
            Sender(tx.id, tx.trust).sendWithRetry("127.0.0.1", port, listOf(GeneratedSource("d.bin", 200 * MIB, 5)),
                SendOptions(tx.hello, pin = PIN), TxHooks(), attempts = 3, pauseMs = 100)
            fail("must stop")
        } catch (e: CancelledException) {}
        repeat(50) { if (inDir.list()!!.isNotEmpty()) Thread.sleep(100) }
        assertEquals(emptyList<String>(), inDir.list()!!.sorted())
        r.stop()
    }
}
