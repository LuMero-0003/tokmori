package io.github.lumero.tokmori

import org.junit.Assert.assertEquals
import org.junit.Test

class UpdateRulesTest {
    private val own = UpdateRules.App("a.b", 15, "0.4.0", setOf("key"))
    private val new = UpdateRules.App("a.b", 16, "0.4.1", setOf("key"))

    private fun problem(apk: UpdateRules.App?) = UpdateRules.problem(own, apk, "0.4.1")

    @Test
    fun onlyANewerVersionOfThisAppByTheSameSigner() {
        assertEquals(null, problem(new))
        assertEquals("unreadable", problem(null))
        assertEquals("package", problem(new.copy(name = "a.b.c")))
        assertEquals("version", problem(new.copy(code = 15)))
        assertEquals("version", problem(new.copy(code = 14)))
        assertEquals("version", problem(new.copy(version = "0.4.2")))
        assertEquals("version", problem(new.copy(version = null)))
        assertEquals("signer", problem(new.copy(signers = setOf("other"))))
        assertEquals("signer", problem(new.copy(signers = setOf("key", "other"))))
        assertEquals("signer", problem(new.copy(signers = emptySet())))
        // Not even when this app's own cannot be read.
        assertEquals(
            "signer",
            UpdateRules.problem(own.copy(signers = emptySet()), new.copy(signers = emptySet()), "0.4.1"),
        )
    }
}
