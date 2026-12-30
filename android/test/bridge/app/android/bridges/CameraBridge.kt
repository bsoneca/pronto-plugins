package dev.pronto.bridge

import android.app.Dialog
import android.view.Gravity
import android.widget.Button
import android.widget.FrameLayout
import androidx.activity.ComponentActivity
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageCapture
import androidx.camera.core.ImageCaptureException
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.lifecycle.awaitInstance
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.withTimeout
import org.json.JSONObject

// Stands in for a vendor's camera library: a full screen of its own that takes one picture and answers with its size.
class CameraBridge : Bridge {
    override suspend fun open(activity: ComponentActivity, message: JSONObject, say: (JSONObject) -> Unit): JSONObject {
        val answer = CompletableDeferred<JSONObject>()
        val camera = ProcessCameraProvider.awaitInstance(activity)
        val preview = PreviewView(activity)
        val capture = ImageCapture.Builder().build()
        val dialog = Dialog(activity, android.R.style.Theme_Black_NoTitleBar_Fullscreen)
        val take = Button(activity).apply {
            text = "Take"
            isAllCaps = false
            setOnClickListener {
                capture.takePicture(ContextCompat.getMainExecutor(activity), object : ImageCapture.OnImageCapturedCallback() {
                    override fun onCaptureSuccess(image: ImageProxy) {
                        answer.complete(JSONObject().put("outcome", "finished").put("session", message.getString("session")).put("width", image.width).put("height", image.height))
                        image.close()
                    }
                    override fun onError(e: ImageCaptureException) { answer.completeExceptionally(e) }
                })
            }
        }
        dialog.setContentView(FrameLayout(activity).apply {
            addView(preview)
            addView(take, FrameLayout.LayoutParams(FrameLayout.LayoutParams.WRAP_CONTENT, FrameLayout.LayoutParams.WRAP_CONTENT, Gravity.CENTER))
        })
        dialog.setOnCancelListener { answer.complete(JSONObject().put("outcome", "abandoned")) }
        try {
            camera.bindToLifecycle(activity, CameraSelector.DEFAULT_BACK_CAMERA, Preview.Builder().build().also { it.surfaceProvider = preview.surfaceProvider }, capture)
            dialog.show()
            say(JSONObject().put("kind", "shown"))
            return withTimeout(message.getLong("limit")) { answer.await() }
        } finally {
            dialog.dismiss()
            camera.unbindAll()
        }
    }
}
