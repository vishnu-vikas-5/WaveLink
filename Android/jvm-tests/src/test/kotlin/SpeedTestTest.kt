import com.vishnu.vtransfer.speedtest.SpeedTest
import com.vishnu.vtransfer.speedtest.SpeedTestResult
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class SpeedTestTest {
    @Test
    fun verdictMath() {
        // 16.7 MB/s -> 20 GB in about 20 minutes
        val r = SpeedTestResult(bytesReceived = 167_000_000L, microseconds = 10_000_000L)
        assertEquals(16.7, r.megabytesPerSecond, 1e-9)
        assertEquals(19.96, r.minutesFor20GB, 0.01)
        assertTrue(r.passes20MinuteTarget)
        assertEquals("At this speed, 20 GB takes 20.0 minutes. Target 20 min: PASS.", r.verdict)
        val slow = SpeedTestResult(100_000_000L, 10_000_000L)
        assertEquals("At this speed, 20 GB takes 33.3 minutes. Target 20 min: FAIL.", slow.verdict)
    }

    @Test
    fun loopbackRoundTrip() {
        val rx = SpeedTest()
        var received: SpeedTestResult? = null
        rx.startReceiver { received = it }
        Thread.sleep(200)
        val result = SpeedTest.run("127.0.0.1", 2)
        rx.stopReceiver()
        Thread.sleep(200)
        assertTrue(result.bytesReceived > 0)
        assertEquals(result, received)
        println("loopback (not Wi-Fi): %.0f MB/s".format(result.megabytesPerSecond))
    }
}

class SpeedTestInteropTest {
    /** Kotlin sender against the Python reference receiver (tools/wavelink_speedtest.py). */
    @Test
    fun kotlinSenderToPythonReceiver() {
        val script = java.io.File("../../tools/wavelink_speedtest.py").canonicalFile
        val proc = ProcessBuilder("python3", "-I", script.path, "serve").redirectErrorStream(true).start()
        try {
            Thread.sleep(800)
            val result = SpeedTest.run("127.0.0.1", 2)
            assertTrue(result.bytesReceived > 0)
            println("kotlin -> python loopback: %.0f MB/s".format(result.megabytesPerSecond))
        } finally {
            proc.destroy()
        }
    }
}
