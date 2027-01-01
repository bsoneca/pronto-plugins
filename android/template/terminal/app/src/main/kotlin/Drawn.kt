package __APPLICATION_ID__

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.RectF
import android.net.Uri
import android.util.Base64
import com.caverock.androidsvg.RenderOptions
import com.caverock.androidsvg.SVG
import java.io.File
import java.io.FileNotFoundException
import java.net.URL
import java.security.MessageDigest
import kotlin.math.max
import kotlin.math.min

// The pictures a page asks to have drawn for a box (compile.js, pronto-draw): an SVG, which neither renderer decodes, or
// a CSS mask's shape filled with a colour. Each is drawn once in the app's life, to a file both renderers read.
object Drawn {
    private var drawn: File? = null

    fun asked(url: String) = url.startsWith("pronto-draw:")

    // Where a picture lies in its box and how large it is, in dp (left, top, width, height): CSS's size and position over
    // the picture's own size.
    fun place(w: Float, h: Float, own: Pair<Float, Float>, size: String, x: String, y: String): List<Float> {
        val (ow, oh) = own
        val (pw, ph) = when (size) {
            "contain" -> min(w / ow, h / oh).let { ow * it to oh * it }
            "cover" -> max(w / ow, h / oh).let { ow * it to oh * it }
            else -> {
                val (a, b) = size.split("x").map { it.toFloat() }
                when {
                    a > 0 && b > 0 -> a to b
                    a > 0 -> a to a * oh / ow
                    b > 0 -> b * ow / oh to b
                    else -> ow to oh
                }
            }
        }
        fun at(v: String, room: Float) = if (v.endsWith("p")) room * v.dropLast(1).toFloat() / 100 else v.toFloat()
        return listOf(at(x, w - pw), at(y, h - ph), pw, ph)
    }

    // The drawn picture, or null when its source cannot be read. It waits on the network: never on the main thread.
    fun file(context: Context, base: String, url: String): File? = runCatching {
        val folder = synchronized(this) {
            drawn ?: File(context.cacheDir, "pronto-drawn").also { it.deleteRecursively(); it.mkdirs(); drawn = it }
        }
        val name = MessageDigest.getInstance("SHA-256").digest(url.toByteArray()).joinToString("") { "%02x".format(it) }
        val file = File(folder, "$name.png")
        if (file.exists()) return file
        val asked = Uri.parse(url)
        val picture = draw(asked, source(context, base, asked.getQueryParameter("src")!!), context.resources.displayMetrics.density)
        // Two may draw the same one at once: each writes its own file, and the name is given to a whole one.
        val part = File.createTempFile("part", null, folder)
        check(part.outputStream().use { picture.compress(Bitmap.CompressFormat.PNG, 100, it) }) { "the picture could not be written" }
        check(part.renameTo(file)) { "the picture could not be kept" }
        file
    }.onFailure { android.util.Log.w("pronto", DeviceLog.failure(LaunchPolicy.driven(context), "a picture was not drawn", it)) }.getOrNull()

    private fun source(context: Context, base: String, src: String): ByteArray {
        if (src.startsWith("data:")) {
            val (head, body) = src.split(",", limit = 2)
            return if (head.endsWith(";base64")) Base64.decode(body, Base64.DEFAULT) else Uri.decode(body).toByteArray()
        }
        val asset = shippedAsset(base, src)?.let { try { context.assets.open(Uri.decode(it)) } catch (_: FileNotFoundException) { null } }
        return (asset ?: URL(src).openConnection().apply { connectTimeout = 15_000; readTimeout = 15_000 }.getInputStream()).use { it.readBytes() }
    }

    private fun draw(asked: Uri, bytes: ByteArray, density: Float): Bitmap {
        fun get(name: String) = asked.getQueryParameter(name)!!
        val w = get("w").toFloat()
        val h = get("h").toFloat()
        val bitmap = Bitmap.createBitmap(max(1, (w * density).toInt()), max(1, (h * density).toInt()), Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap).apply { scale(density, density) }
        val raster = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
        if (raster != null) {
            val (left, top, wide, high) = place(w, h, raster.width.toFloat() to raster.height.toFloat(), get("size"), get("x"), get("y"))
            canvas.drawBitmap(raster, null, RectF(left, top, left + wide, top + high), Paint(Paint.FILTER_BITMAP_FLAG))
        } else {
            val svg = SVG.getFromInputStream(bytes.inputStream())
            val box = svg.documentViewBox
            // One with no size of its own has its view box's, and with neither it fills the box, as in a browser.
            val own = when {
                svg.documentWidth > 0 && svg.documentHeight > 0 -> svg.documentWidth to svg.documentHeight
                box != null -> box.width() to box.height()
                else -> w to h
            }
            val size = if (svg.documentWidth <= 0 && get("size") == "0x0") "contain" else get("size")
            if (box == null) svg.setDocumentViewBox(0f, 0f, own.first, own.second)
            svg.setDocumentWidth("100%")
            svg.setDocumentHeight("100%")
            val (left, top, wide, high) = place(w, h, own, size, get("x"), get("y"))
            svg.renderToCanvas(canvas, RenderOptions.create().viewPort(left, top, wide, high))
        }
        asked.getQueryParameter("color")?.let { canvas.drawColor(Color.parseColor(it), PorterDuff.Mode.SRC_IN) }
        return bitmap
    }
}
