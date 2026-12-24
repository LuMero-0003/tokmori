package io.github.lumero.tokmori

import java.io.InputStream
import java.io.OutputStream
import java.security.MessageDigest

/** The one update there may be in this process, whichever activity began it. */
class UpdateSlot {
    private var owner: Any? = null
    private var session: Int? = null

    @Synchronized
    fun take(who: Any): Boolean {
        if (owner != null) return false
        owner = who
        return true
    }

    @Synchronized
    fun free(who: Any) {
        if (owner !== who) return
        owner = null
        session = null
    }

    @Synchronized
    fun isFree() = owner == null

    @Synchronized
    fun holds(who: Any) = owner === who

    /** The session [id] is of the update of [who]. */
    @Synchronized
    fun waitsFor(who: Any, id: Int) {
        if (owner === who) session = id
    }

    /** Whose update the session [id] is of; null for any other session. */
    @Synchronized
    fun ownerOf(id: Int): Any? = if (session == id) owner else null
}

/** Android's session, as far as [handOver] needs it. */
interface UpdateSession {
    fun write(): OutputStream
    fun commit()

    /** Must not throw. */
    fun abandon()
}

object UpdateHandover {
    /**
     * Copies [apk] into [session] and commits that, if what was copied has
     * the SHA-256 [sha256] and it is [wanted] still. Whatever else happens,
     * the session is abandoned. A word for what is wrong, or null.
     */
    fun handOver(
        apk: InputStream,
        sha256: String,
        session: UpdateSession,
        wanted: () -> Boolean,
    ): String? {
        var committed = false
        try {
            val copied = session.write().use { copyHashed(apk, it) }
            if (copied != sha256) return "changed"
            if (!wanted()) return "failed"
            session.commit()
            committed = true
            return null
        } finally {
            if (!committed) session.abandon()
        }
    }

    private fun copyHashed(from: InputStream, to: OutputStream): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(64 * 1024)
        while (true) {
            val read = from.read(buffer)
            if (read < 0) break
            digest.update(buffer, 0, read)
            to.write(buffer, 0, read)
        }
        return hex(digest.digest())
    }

    fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it) }
}
