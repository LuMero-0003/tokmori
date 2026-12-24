package io.github.lumero.tokmori

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    /** Those that wait for the answer to the camera question. */
    private val cameraQuestions = mutableListOf<MethodChannel.Result>()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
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
    }
}
