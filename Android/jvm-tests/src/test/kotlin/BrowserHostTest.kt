import com.vishnu.vtransfer.networking.LocalIPAddress
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class BrowserHostTest {
    @Test fun privateV4() {
        assertTrue(LocalIPAddress.isPrivateV4("192.168.43.1"))
        assertTrue(LocalIPAddress.isPrivateV4("172.20.10.2"))
        assertTrue(LocalIPAddress.isPrivateV4("10.0.0.7"))
        assertFalse(LocalIPAddress.isPrivateV4("192.0.0.2"))   // iOS 18 hotspot client address
        assertFalse(LocalIPAddress.isPrivateV4("100.64.1.1"))
    }

    @Test fun v6Kinds() {
        assertEquals(1, LocalIPAddress.v6Kind("2401:4900:1:2::5"))
        assertEquals(2, LocalIPAddress.v6Kind("fd12:3456::1"))
        assertEquals(0, LocalIPAddress.v6Kind("fe80::1"))
    }

    @Test fun runsOnThisMachine() {
        // Whatever this machine has, the answer is null, a dotted IPv4 or a bracketed IPv6.
        val h = LocalIPAddress.browserHost()
        if (h != null) assertTrue(h.startsWith("[") || h.count { it == '.' } == 3, h)
    }
}
