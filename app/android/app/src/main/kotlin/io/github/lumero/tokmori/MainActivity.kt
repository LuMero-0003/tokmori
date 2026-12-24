package io.github.lumero.tokmori

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private lateinit var updates: UpdateInstaller

    /** Waits for the user to be back from the installing permission. */
    private var installQuestion: MethodChannel.Result? = null

    /** Those that wait for the answer to the camera question. */
    private val cameraQuestions = mutableListOf<MethodChannel.Result>()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        updates = UpdateInstaller(this)
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "tokmori/camera",
            ScannerView.Factory(this, flutterEngine.dartExecutor.binaryMessenger),
        )
        // See lib/mobile/native.dart.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tokmori/phone")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "askForCamera" -> askForCamera(result)
                    "canAskForCamera" -> result.success(
                        shouldShowRequestPermissionRationale(Manifest.permission.CAMERA)
                    )
                    "openAppSettings" -> {
                        startActivity(
                            Intent(
                                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                Uri.fromParts("package", packageName, null),
                            )
                        )
                        result.success(null)
                    }
                    "mayInstallApps" -> result.success(updates.mayInstall())
                    "askToInstallApps" -> askToInstall(result)
                    "beginUpdate" -> updates.begin { path, problem ->
                        if (problem == null) result.success(path) else result.error(problem, null, null)
                    }
                    "endUpdate" -> {
                        updates.end()
                        result.success(null)
                    }
                    "installUpdate" -> updates.install(
                        call.argument<String>("version")!!,
                        call.argument<String>("sha256")!!,
                        result::success,
                    )
                    // No address is taken from Dart, let alone from the network.
                    "openReleasePage" -> {
                        startActivity(
                            Intent(
                                Intent.ACTION_VIEW,
                                Uri.parse("https://github.com/LuMero-0003/tokmori/releases/latest"),
                            )
                        )
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onResume() {
        super.onResume()
        updates.onResume()
    }

    override fun onPause() {
        updates.onPause()
        super.onPause()
    }

    override fun onDestroy() {
        updates.onDestroy()
        super.onDestroy()
    }

    private fun askToInstall(result: MethodChannel.Result) {
        if (updates.mayInstall()) return result.success(true)
        installQuestion?.success(false)
        installQuestion = result
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(updates.permissionPage(), INSTALL_QUESTION)
        } catch (_: ActivityNotFoundException) {
            installQuestion = null
            result.error("no_page", null, null)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != INSTALL_QUESTION) return
        installQuestion?.success(updates.mayInstall())
        installQuestion = null
    }

    private fun mayUseCamera() =
        checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    private fun askForCamera(result: MethodChannel.Result) {
        if (mayUseCamera()) return result.success(true)
        cameraQuestions.add(result)
        // One question at a time; it answers all.
        if (cameraQuestions.size == 1) {
            requestPermissions(arrayOf(Manifest.permission.CAMERA), CAMERA_QUESTION)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != CAMERA_QUESTION) return
        val asked = cameraQuestions.toList()
        cameraQuestions.clear()
        asked.forEach { it.success(mayUseCamera()) }
    }

    private companion object {
        const val CAMERA_QUESTION = 1
        const val INSTALL_QUESTION = 2
    }
}
