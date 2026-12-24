package io.github.lumero.tokmori

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Log
import androidx.core.content.ContextCompat
import androidx.core.content.IntentCompat
import androidx.core.content.pm.PackageInfoCompat
import java.io.File
import java.io.IOException
import java.security.MessageDigest
import java.util.concurrent.Executors

/**
 * Hands a downloaded APK to Android's installer, which asks the user; see
 * lib/mobile/native.dart. The file has one place, in the cache that no
 * other app can write to, and is gone once Android has its copy.
 */
class UpdateInstaller(private val activity: Activity) {
    private val file = File(activity.cacheDir, "update/tokenmori.apk")
    private val work = Executors.newSingleThreadExecutor()
    private val installer get() = activity.packageManager.packageInstaller

    /** Those that wait for the end of an installation. */
    private var done: ((String) -> Unit)? = null

    /** Android's question, for when this app is on screen. */
    private var question: Intent? = null
    private var onScreen = false

    private val results = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            when (val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, UNKNOWN)) {
                PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                    question = IntentCompat.getParcelableExtra(intent, Intent.EXTRA_INTENT, Intent::class.java)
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
    }

    init {
        ContextCompat.registerReceiver(
            activity,
            results,
            IntentFilter(ACTION_RESULT),
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
        // Of a run that ended halfway: it starts over.
        work.execute { clear() }
    }

    fun onResume() {
        onScreen = true
        ask()
    }

    fun onPause() {
        onScreen = false
    }

    fun onDestroy() {
        activity.unregisterReceiver(results)
        work.shutdown()
    }

    fun mayInstall(): Boolean =
        Build.VERSION.SDK_INT < 26 || activity.packageManager.canRequestPackageInstalls()

    /** The setting for that, for startActivityForResult. */
    fun permissionPage() = Intent(
        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
        Uri.fromParts("package", activity.packageName, null),
    )

    /** The file's path, with nothing there. */
    fun newFile(answer: (String?) -> Unit) = work.execute {
        clear()
        val ready = file.parentFile!!.let { it.isDirectory || it.mkdirs() }
        activity.runOnUiThread { answer(if (ready) file.path else null) }
    }

    /** Installs the file as [version]; [answer] gets a word for how it went. */
    fun install(version: String, answer: (String) -> Unit) {
        if (done != null) return answer("failed")
        done = answer
        work.execute {
            val problem = try {
                UpdateRules.problem(own(), downloaded(), version) ?: commit()
            } catch (e: IOException) {
                Log.w(TAG, "update: not handed over (${e.javaClass.simpleName})")
                "failed"
            } catch (e: SecurityException) {
                Log.w(TAG, "update: not handed over (${e.javaClass.simpleName})")
                "failed"
            } finally {
                clear()
            }
            if (problem != null) activity.runOnUiThread { finish(problem) }
        }
    }

    /** Null: Android has it, and [results] tells the rest. */
    private fun commit(): String? {
        for (left in installer.mySessions) installer.abandonSession(left.sessionId)
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(activity.packageName)
        params.setSize(file.length())
        // Never without asking the user.
        if (Build.VERSION.SDK_INT >= 31) {
            params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_REQUIRED)
        }
        val id = installer.createSession(params)
        installer.openSession(id).use { session ->
            session.openWrite("tokenmori", 0, file.length()).use { out ->
                file.inputStream().use { it.copyTo(out) }
                session.fsync(out)
            }
            // Android adds what came of it: it has to be mutable.
            val mutable = if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
            val result = PendingIntent.getBroadcast(
                activity,
                id,
                Intent(ACTION_RESULT).setPackage(activity.packageName),
                PendingIntent.FLAG_UPDATE_CURRENT or mutable,
            )
            session.commit(result.intentSender)
        }
        return null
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

    private fun clear() {
        if (file.exists() && !file.delete()) Log.w(TAG, "update: the file could not be deleted")
    }

    private fun own() =
        app(activity.packageManager.getPackageInfo(activity.packageName, SIGNERS))

    private fun downloaded(): UpdateRules.App? =
        activity.packageManager.getPackageArchiveInfo(file.path, SIGNERS)?.let(::app)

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
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    private companion object {
        const val TAG = "tokenmori"
        const val ACTION_RESULT = "io.github.lumero.tokmori.INSTALL_RESULT"
        const val UNKNOWN = -100

        @Suppress("DEPRECATION")
        val SIGNERS = if (Build.VERSION.SDK_INT >= 28) {
            PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            PackageManager.GET_SIGNATURES
        }
    }
}
