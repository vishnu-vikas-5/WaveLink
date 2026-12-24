import com.vishnu.vtransfer.v2.Hello
import com.vishnu.vtransfer.v2.V1Probe
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.net.ServerSocket
import kotlin.concurrent.thread

/** Negotiation against fake old and new peers on the v1 port. */
class V1ProbeTest {
    private val me = Hello("me", "Phone", "android")

    private fun fakeServer(banner: Boolean, replyVersion: Int?): Int {
        val ss = ServerSocket(0)
        thread(isDaemon = true) {
            ss.accept().use { s ->
                if (banner) { s.getOutputStream().write("AETHERLINK_NAME:Old Phone\n".toByteArray()); s.getOutputStream().flush() }
                val h = ByteArray(8); java.io.DataInputStream(s.getInputStream()).readFully(h)
                val len = ((h[6].toInt() and 0xFF) shl 8) or (h[7].toInt() and 0xFF)
                java.io.DataInputStream(s.getInputStream()).readFully(ByteArray(len))
                if (replyVersion != null) {
                    val j = org.json.JSONObject().put("deviceId", "x").put("deviceName", "y").put("deviceType", "android").put("protocolVersion", replyVersion)
                    if (replyVersion >= 2) j.put("v2Port", 52343)
                    s.getOutputStream().write(V1Probe.v1Frame(1, j.toString().toByteArray()))
                    s.getOutputStream().flush()
                } else Thread.sleep(3000)
            }
            ss.close()
        }
        return ss.localPort
    }

    @Test fun oldAndroidWithBannerIsV1() = assertNull(V1Probe.probe("127.0.0.1", fakeServer(true, 1), me, 52343))
    @Test fun oldMacSilentIsV1() = assertNull(V1Probe.probe("127.0.0.1", fakeServer(false, null), me, 52343))
    @Test fun newAndroidWithBannerIsV2() = assertEquals(52343, V1Probe.probe("127.0.0.1", fakeServer(true, 2), me, 52343))
    @Test fun newMacIsV2() = assertEquals(52343, V1Probe.probe("127.0.0.1", fakeServer(false, 2), me, 52343))
}
