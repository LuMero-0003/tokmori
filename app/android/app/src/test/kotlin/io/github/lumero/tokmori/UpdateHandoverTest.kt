package io.github.lumero.tokmori

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream

class UpdateHandoverTest {
    private val abc = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

    private class Session(
        val out: OutputStream = ByteArrayOutputStream(),
        val onCommit: () -> Unit = {},
    ) : UpdateSession {
        val calls = mutableListOf<String>()
        override fun write() = out
        override fun commit() {
            calls += "commit"
            onCommit()
        }
        override fun abandon() {
            calls += "abandon"
        }
    }

    private fun handOver(session: Session, apk: InputStream = "abc".byteInputStream(), wanted: Boolean = true) =
        UpdateHandover.handOver(apk, abc, session) { wanted }

    @Test
    fun whatWasVerifiedIsCommitted() {
        val session = Session()
        assertNull(handOver(session))
        assertEquals("abc", session.out.toString())
        assertEquals(listOf("commit"), session.calls)
    }

    @Test
    fun otherBytesAreNot() {
        for (bytes in listOf("abd", "", "abcd")) {
            val session = Session()
            assertEquals("changed", handOver(session, bytes.byteInputStream()))
            assertEquals(listOf("abandon"), session.calls)
        }
    }

    @Test
    fun aSessionIsNeverLeftBehind() {
        val full = object : OutputStream() {
            override fun write(b: Int) = throw IOException("full")
        }
        val unreadable = object : InputStream() {
            override fun read() = throw IOException("gone")
        }
        for ((session, apk) in listOf(
            Session(out = full) to "abc".byteInputStream(),
            Session() to unreadable,
        )) {
            try {
                handOver(session, apk)
                fail()
            } catch (_: IOException) {
                assertEquals(listOf("abandon"), session.calls)
            }
        }
        val refused = Session(onCommit = { throw SecurityException("no") })
        try {
            handOver(refused)
            fail()
        } catch (_: SecurityException) {
            assertEquals(listOf("commit", "abandon"), refused.calls)
        }
        // The app's screen is gone meanwhile.
        val late = Session()
        assertEquals("failed", handOver(late, wanted = false))
        assertEquals(listOf("abandon"), late.calls)
    }

    @Test
    fun oneUpdateInTheProcess() {
        val slot = UpdateSlot()
        val (a, b) = Any() to Any()
        assertTrue(slot.isFree())
        assertTrue(slot.take(a))
        assertFalse(slot.take(b))
        assertFalse(slot.take(a))
        slot.free(b)
        assertTrue(slot.holds(a))
        assertFalse(slot.holds(b))
        slot.free(a)
        assertTrue(slot.isFree())
        assertTrue(slot.take(b))
    }

    @Test
    fun aResultIsOnlyForItsOwnSession() {
        val slot = UpdateSlot()
        val (a, b) = Any() to Any()
        slot.take(a)
        assertNull(slot.ownerOf(7))
        slot.waitsFor(b, 8)
        assertNull(slot.ownerOf(8))
        slot.waitsFor(a, 7)
        assertSame(a, slot.ownerOf(7))
        assertNull(slot.ownerOf(6))
        // The delayed end of the one before.
        slot.free(a)
        slot.take(b)
        assertNull(slot.ownerOf(7))
        slot.waitsFor(b, 9)
        assertNull(slot.ownerOf(7))
        assertSame(b, slot.ownerOf(9))
    }
}
