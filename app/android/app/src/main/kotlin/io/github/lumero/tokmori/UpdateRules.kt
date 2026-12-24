package io.github.lumero.tokmori

/** Which APK may be handed to Android's installer. */
object UpdateRules {
    /** [signers]: the SHA-256 of the certificates it is signed with. */
    data class App(
        val name: String,
        val code: Long,
        val version: String?,
        val signers: Set<String>,
    )

    /**
     * Why [apk] is not the update of [own] to [version] (a word for
     * `installProblem` in phone_update.dart), or null when it is. Android
     * checks the signature and the version code again.
     */
    fun problem(own: App, apk: App?, version: String): String? = when {
        apk == null -> "unreadable"
        apk.name != own.name -> "package"
        apk.code <= own.code || apk.version != version -> "version"
        apk.signers.isEmpty() || apk.signers != own.signers -> "signer"
        else -> null
    }
}
