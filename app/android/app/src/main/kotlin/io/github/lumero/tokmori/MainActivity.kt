package io.github.lumero.tokmori

import android.Manifest
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // See lib/mobile/camera_scanner.dart.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tokmori/camera")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "canAskAgain" -> result.success(
                        shouldShowRequestPermissionRationale(Manifest.permission.CAMERA)
                    )
                    "openSettings" -> {
                        startActivity(
                            Intent(
                                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                Uri.fromParts("package", packageName, null),
                            )
                        )
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
