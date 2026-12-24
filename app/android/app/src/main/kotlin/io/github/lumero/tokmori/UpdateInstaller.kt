package io.github.lumero.tokmori

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentSender
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Log
import androidx.core.content.IntentCompat
import androidx.core.content.pm.PackageInfoCompat
import java.io.File
import java.io.FilterOutputStream
import java.io.IOException
import java.io.OutputStream
import java.security.MessageDigest
import java.util.concurrent.Executors

/**
 * Hands a downloaded APK to Android's installer, which asks the user; see
 * lib/mobile/native.dart. There is one update at a time in the process
 * ([begin] to [end]), with a file of its own in the cache, where no other
 * app can write.
 */
class UpdateInstaller(private val activity: Activity) {
    private val folder = File(activity.cacheDir, "update")
    private val installer get() = activity.packageManager.packageInstaller

    /** The present update's; null when there is none. */
    @Volatile
    private var file: File? = null

    /** Waits for the end of an installation. */
    private var done: ((String) -> Unit)? = null

    /** Android's question, for when this app is on screen. */
    private var question: Intent? = null
    private var onScreen = false

    init {
        // Of a run that ended halfway: it starts over.
        work.execute { if (slot.isFree()) tidy() }
    }

    fun onResume() {
        onScreen = true
        ask()
    }

    fun onPause() {
        onScreen = false
    }

    fun onDestroy() = end()

    fun mayInstall(): Boolean =
        Build.VERSION.SDK_INT < 26 || activity.packageManager.canRequestPackageInstalls()

    /** The setting for that, for startActivityForResult. */
    fun permissionPage() = Intent(
        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
        Uri.fromParts("package", activity.packageName, null),
    )

    /**
     * [answer] gets the path of a new, empty file for the APK, or null and
     * why there is none: "busy" with another update, or "no_file".
     */
    fun begin(answer: (path: String?, problem: String?) -> Unit) {
        if (!slot.take(this)) return answer(null, "busy")
        work.execute {
            tidy()
            val made = try {
                folder.mkdirs()
                File.createTempFile("tokenmori", ".apk", folder)
            } catch (e: IOException) {
                Log.w(TAG, "update: no file (${e.javaClass.simpleName})")
                null
            }
            file = made
            if (made == null) slot.free(this)
            activity.runOnUiThread { answer(made?.path, if (made == null) "no_file" else null) }
        }
    }

    /** The update is over, however it went. */
    fun end() {
        slot.free(this)
        question = null
        done = null
        val left = file ?: return
        file = null
        work.execute { delete(left) }
    }

    /**
     * Installs the file as [version] if its SHA-256 is [sha256]; [answer]
     * gets a word for how it went.
     */
    fun install(version: String, sha256: String, answer: (String) -> Unit) {
        val apk = file
        if (apk == null || done != null || !slot.holds(this)) return answer("failed")
        done = answer
        work.execute {
            val problem = try {
                UpdateRules.problem(own(), downloaded(apk), version) ?: handOver(apk, sha256)
            } catch (e: Exception) {
                // Files, the installer's refusals, too many sessions.
                Log.w(TAG, "update: not handed over (${e.javaClass.simpleName})")
                "failed"
            } finally {
                delete(apk)
            }
            if (problem != null) activity.runOnUiThread { finish(problem) }
        }
    }

    /** Null: Android has it, and [onResult] tells the rest. */
    private fun handOver(apk: File, sha256: String): String? {
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(activity.packageName)
        params.setSize(apk.length())
        // Never without asking the user.
        if (Build.VERSION.SDK_INT >= 31) {
            params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_REQUIRED)
        }
        val id = installer.createSession(params)
        // Before anything else: should this process end now, the next one
        // finds it.
        sessions(activity).edit().putInt(SESSION, id).commit()
        slot.waitsFor(this, id)
        val session = object : UpdateSession {
            private var open: PackageInstaller.Session? = null

            override fun write(): OutputStream {
                val to = installer.openSession(id).also { open = it }
                val out = to.openWrite("tokenmori", 0, apk.length())
                return object : FilterOutputStream(out) {
                    override fun write(b: ByteArray, off: Int, len: Int) = out.write(b, off, len)
                    override fun close() {
                        to.fsync(out)
                        out.close()
                    }
                }
            }

            override fun commit() {
                open!!.commit(result(id))
                open!!.close()
            }

            override fun abandon() {
                open?.close()
                abandon(id)
            }
        }
        return apk.inputStream().use {
            UpdateHandover.handOver(it, sha256, session) { slot.holds(this) }
        }
    }

    private fun result(id: Int): IntentSender {
        // Android adds what came of it: it has to be mutable.
        val mutable = if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
        return PendingIntent.getBroadcast(
            activity,
            id,
            Intent(activity, UpdateResultReceiver::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or mutable,
        ).intentSender
    }

    private fun onResult(status: Int, asks: Intent?) {
        when (status) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                question = asks
                ask()
            }
            PackageInstaller.STATUS_SUCCESS -> finish("installed")
            PackageInstaller.STATUS_FAILURE_ABORTED -> finish("aborted")
            PackageInstaller.STATUS_FAILURE_BLOCKED -> finish("blocked")
            PackageInstaller.STATUS_FAILURE_STORAGE -> finish("storage")
            else -> {
                Log.w(TAG, "update: not installed ($status)")
                finish("failed")
            }
        }
    }

    private fun ask() {
        if (!onScreen) return
        val intent = question ?: return
        question = null
        activity.startActivity(intent)
    }

    private fun finish(result: String) {
        question = null
        val answer = done
        done = null
        answer?.invoke(result)
    }

    /** Leaves nothing of earlier updates, whose sessions alone are noted. */
    private fun tidy() {
        val id = sessions(activity).getInt(SESSION, NONE)
        if (id != NONE) abandon(id)
        folder.listFiles()?.forEach(::delete)
    }

    private fun abandon(id: Int) {
        try {
            if (installer.mySessions.any { it.sessionId == id }) installer.abandonSession(id)
        } catch (e: SecurityException) {
            // It ended in between.
            Log.w(TAG, "update: session not abandoned (${e.javaClass.simpleName})")
        }
        forget(activity, id)
    }

    private fun delete(file: File) {
        if (file.exists() && !file.delete()) Log.w(TAG, "update: the file could not be deleted")
    }

    private fun own() =
        app(activity.packageManager.getPackageInfo(activity.packageName, SIGNERS))

    private fun downloaded(apk: File): UpdateRules.App? =
        activity.packageManager.getPackageArchiveInfo(apk.path, SIGNERS)?.let(::app)

    private fun app(info: PackageInfo): UpdateRules.App {
        val signatures = if (Build.VERSION.SDK_INT >= 28) {
            info.signingInfo?.apkContentsSigners
        } else {
            @Suppress("DEPRECATION")
            info.signatures
        }
        return UpdateRules.App(
            info.packageName,
            PackageInfoCompat.getLongVersionCode(info),
            info.versionName,
            signatures.orEmpty().map { sha256(it.toByteArray()) }.toSet(),
        )
    }

    private fun sha256(bytes: ByteArray) =
        UpdateHandover.hex(MessageDigest.getInstance("SHA-256").digest(bytes))

    companion object {
        private const val TAG = "tokenmori"
        private const val SESSION = "session"
        private const val NONE = -1

        private val slot = UpdateSlot()

        /** One thread for all: what is tidied up is never of an update begun since. */
        private val work = Executors.newSingleThreadExecutor()

        /** The session of the last update that was handed over. */
        private fun sessions(context: Context) =
            context.getSharedPreferences("update", Context.MODE_PRIVATE)

        private fun forget(context: Context, id: Int) {
            val saved = sessions(context)
            if (saved.getInt(SESSION, NONE) == id) saved.edit().remove(SESSION).apply()
        }

        /** From [UpdateResultReceiver]; of another session it is no news. */
        fun onResult(context: Context, intent: Intent) {
            val id = intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, NONE)
            val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, UNKNOWN)
            if (status != PackageInstaller.STATUS_PENDING_USER_ACTION) forget(context, id)
            val asks = IntentCompat.getParcelableExtra(intent, Intent.EXTRA_INTENT, Intent::class.java)
            (slot.ownerOf(id) as? UpdateInstaller)?.onResult(status, asks)
        }

        private const val UNKNOWN = -100

        @Suppress("DEPRECATION")
        private val SIGNERS = if (Build.VERSION.SDK_INT >= 28) {
            PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            PackageManager.GET_SIGNATURES
        }
    }
}

/** Android's word on a session; the app alone can be addressed by it. */
class UpdateResultReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = UpdateInstaller.onResult(context, intent)
}
