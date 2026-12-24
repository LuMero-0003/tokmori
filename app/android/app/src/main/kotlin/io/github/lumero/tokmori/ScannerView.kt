package io.github.lumero.tokmori

import android.app.Activity
import android.content.Context
import android.util.Size
import android.view.View
import androidx.camera.core.CameraSelector
import androidx.camera.core.CameraState
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.Observer
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors

/**
 * The camera's picture for the QR scanner page (lib/mobile/phone_camera.dart).
 * Pictures are read on the phone, by [QrReader], and kept nowhere.
 */
class ScannerView(
    private val activity: Activity,
    messenger: BinaryMessenger,
    id: Int,
) : PlatformView {
    private val channel = MethodChannel(messenger, "tokmori/camera_$id")
    private val preview = PreviewView(activity).apply {
        // A TextureView: Flutter draws it among its own.
        implementationMode = PreviewView.ImplementationMode.COMPATIBLE
    }
    private val main = ContextCompat.getMainExecutor(activity)
    private val worker = Executors.newSingleThreadExecutor()
    private val reader = QrReader()
    private var lastText: String? = null
    private var disposed = false
    private var release: () -> Unit = {}

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    start()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun getView(): View = preview

    override fun dispose() {
        disposed = true
        channel.setMethodCallHandler(null)
        release()
        worker.shutdown()
    }

    private fun start() {
        val provider = ProcessCameraProvider.getInstance(activity)
        provider.addListener({
            if (disposed) return@addListener
            try {
                open(provider.get())
            } catch (_: ExecutionException) {
                trouble() // the phone's cameras cannot be listed
            } catch (_: IllegalArgumentException) {
                trouble() // no camera on the back
            }
        }, main)
    }

    /** Bound to the activity: the camera is let go while the app is away. */
    private fun open(provider: ProcessCameraProvider) {
        val picture = Preview.Builder().build()
        picture.surfaceProvider = preview.surfaceProvider
        val analysis = ImageAnalysis.Builder()
            .setResolutionSelector(
                ResolutionSelector.Builder().setResolutionStrategy(
                    ResolutionStrategy(
                        Size(1920, 1080),
                        ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER,
                    )
                ).build()
            )
            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
            .build()
        analysis.setAnalyzer(worker) { image -> image.use(::read) }
        val owner = activity as LifecycleOwner
        val camera = provider.bindToLifecycle(
            owner, CameraSelector.DEFAULT_BACK_CAMERA, picture, analysis,
        )
        val state = camera.cameraInfo.cameraState
        val observer = Observer<CameraState> { if (isTrouble(it)) trouble() }
        state.observe(owner, observer)
        release = {
            state.removeObserver(observer)
            analysis.clearAnalyzer()
            provider.unbind(picture, analysis)
        }
    }

    /** The others CameraX gets over by itself. */
    private fun isTrouble(state: CameraState): Boolean {
        val error = state.error ?: return false
        return error.type == CameraState.ErrorType.CRITICAL ||
            error.code == CameraState.ERROR_CAMERA_IN_USE ||
            error.code == CameraState.ERROR_MAX_CAMERAS_IN_USE
    }

    private fun trouble() {
        if (!disposed) channel.invokeMethod("trouble", null)
    }

    private fun read(image: ImageProxy) {
        val plane = image.planes[0]
        val brightness = ByteArray(plane.buffer.remaining()).also { plane.buffer.get(it) }
        val text = reader.read(brightness, plane.rowStride, image.width, image.height) ?: return
        main.execute {
            if (disposed || text == lastText) return@execute
            lastText = text
            channel.invokeMethod("text", text)
        }
    }

    class Factory(
        private val activity: Activity,
        private val messenger: BinaryMessenger,
    ) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
        override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
            ScannerView(activity, messenger, viewId)
    }
}
