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
        // See lib/mobile/native.dart.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tokmori/phone")
            .setMethodCallHandler { call, result ->
                when (call.method) {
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
}
