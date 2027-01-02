package __APPLICATION_ID__

import android.content.Context
import android.graphics.Typeface
import android.graphics.drawable.BitmapDrawable
import android.net.Uri
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.OneShotPreDrawListener
import androidx.core.view.children
import androidx.core.widget.NestedScrollView
import androidx.lifecycle.lifecycleScope
import com.bumptech.glide.Glide
import com.bumptech.glide.request.RequestOptions
import com.bumptech.glide.signature.ObjectKey
import com.yandex.div.DivDataTag
import com.yandex.div.core.Div2Context
import com.yandex.div.core.DivActionHandler
import com.yandex.div.core.DivConfiguration
import com.yandex.div.core.DivCustomContainerViewAdapter
import com.yandex.div.core.DivViewFacade
import com.yandex.div.core.expression.variables.DivVariableController
import com.yandex.div.core.extension.DivExtensionHandler
import com.yandex.div.core.font.DivVariableTypefaceProvider
import com.yandex.div.core.images.DivCachedImage
import com.yandex.div.core.images.DivImageDownloadCallback
import com.yandex.div.core.images.DivImageLoader
import com.yandex.div.core.images.LoadReference
import com.yandex.div.core.state.DivStatePath
import com.yandex.div.core.view2.Div2View
import com.yandex.div.data.DivParsingEnvironment
import com.yandex.div.data.Variable
import com.yandex.div.glide.GlideDivImageLoader
import com.yandex.div.json.ParsingErrorLogger
import com.yandex.div.json.expressions.ExpressionResolver
import com.yandex.div2.DivAction
import com.yandex.div2.DivBase
import com.yandex.div2.DivCustom
import com.yandex.div2.DivData
import java.io.FileNotFoundException
import kotlin.math.hypot
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

// The page's cards, drawn by DivKit. Everything of the host that knows the renderer is here: MainActivity owns the
// window, the terminal and the links, and another renderer (react-native/) replaces this file alone.
class Screen(
    private val activity: AppCompatActivity,
    // Where the page's own addresses start (https://host).
    base: String,
    // An action of the drawn page: pronto://<kind>/<element id>.
    private val onGesture: (Uri) -> Unit,
    // A field's id and the value a person gave it.
    private val onInput: (String, String) -> Unit,
    private val onDrawn: () -> Unit,
) {
    // The scrolling page and the layers over it, padded by MainActivity to keep the insets clear.
    val view: FrameLayout
    private val page: NestedScrollView
    val scrollY get() = page.scrollY
    // The number of the page's last scroll request met.
    var scrollMet = 0
        private set
    // The number of the last card drawn.
    @Volatile var shown = 0
        private set
    private val pictures = Pictures(activity, base)
    private val divView: Div2View
    // The page's position: fixed elements, which do not scroll with it. A touch where none of them is goes to the page.
    private val layers: Div2View
    private val sticky: Sticky
    // A field's variable lives here, not in a card: a redraw is a new card, and DivKit's reused
    // input keeps typing into the variable it was first bound to. So that variable is one that
    // outlives every card, and what a person types reaches the page from it.
    private val variables = DivVariableController()
    private val fields = Fields()

    init {
        val fonts = activity.assets.open("terminal-fonts.json").bufferedReader().use { JSONObject(it.readText()) }
        val configuration = DivConfiguration.Builder(pictures)
            .additionalTypefaceProviders(fonts.keys().asSequence().associateWith { family ->
                object : DivVariableTypefaceProvider(activity) {
                    override val typeface: Typeface by lazy { Typeface.Builder(activity.assets, fonts.getString(family)).build() ?: Typeface.DEFAULT }
                }
            })
            .divVariableController(variables)
            .extension(Middle)
            .divCustomContainerViewAdapter(SceneAdapter(activity))
            .actionHandler(object : DivActionHandler() {
                override fun handleAction(action: DivAction, view: DivViewFacade, resolver: ExpressionResolver): Boolean {
                    val url = action.url?.evaluate(resolver) ?: return super.handleAction(action, view, resolver)
                    if (url.scheme != "pronto") return super.handleAction(action, view, resolver)
                    onGesture(url)
                    return true
                }
            })
            .build()
        divView = Div2View(Div2Context(activity, configuration, lifecycleOwner = activity))
        layers = Div2View(Div2Context(activity, configuration, lifecycleOwner = activity))
        // The host scrolls, so a screen is a plain container: a DivKit gallery
        // is a RecyclerView, whose recycled inputs keep typing into the
        // variable of the field they were bound to before a redraw.
        page = NestedScrollView(activity).apply { isFillViewport = true; addView(divView) }
        view = FrameLayout(activity).apply { addView(page); addView(Still(activity).apply { addView(layers) }) }
        sticky = Sticky(page) { page }
    }

    // The card names its fields' variables and the page's values; they are this screen's, so a
    // value the page changed (a form's reset) is set here, and one a person typed is already there.
    fun show(card: JSONObject) {
        val number = card.remove("pronto_card") as Int
        val heard = card.optInt("pronto_heard")
        card.remove("pronto_heard")
        val scroll = card.optJSONObject("pronto_scroll")
        card.remove("pronto_scroll")
        val values = card.optJSONArray("variables")
        card.remove("variables")
        for (i in 0 until (values?.length() ?: 0)) {
            val v = values!!.getJSONObject(i)
            val name = v.getString("name")
            val value = v.optString("value")
            val taken = fields.paged(name, value, heard)
            if (!variables.isDeclared(name)) {
                val field = Variable.StringVariable(name, value)
                field.addObserver { changed ->
                    val now = changed.getValue().toString()
                    if (fields.typed(name, now)) onInput(name.removePrefix("v_"), now)
                }
                variables.declare(field)
            } else if (taken) {
                variables.get(name)?.set(value)
            }
        }
        val stuck = card.remove("pronto_sticky") as JSONArray?
        val over = card.remove("pronto_layers") as JSONObject?
        layers.visibility = if (over == null) View.GONE else View.VISIBLE
        if (over != null) layers.setData(DivData(DivParsingEnvironment(ParsingErrorLogger.LOG), over), DivDataTag("layers"))
        divView.setData(DivData(DivParsingEnvironment(ParsingErrorLogger.LOG), card), DivDataTag("screen"))
        sticky.show(stuck)
        val request = scroll?.optInt("n") ?: scrollMet
        if (request != scrollMet) {
            // Once the new page is laid out, and before it is seen.
            OneShotPreDrawListener.add(page) {
                page.fling(0) // one still under way would carry the new page on
                val y = Place.of(scroll!!, page)
                if (scroll.optBoolean("smooth")) page.smoothScrollTo(0, y) else page.scrollTo(0, y)
                scrollMet = request
            }
            page.invalidate()
        }
        shown = number
        onDrawn()
    }

    // An image's own width and height in pixels, 0 by 0 when it cannot be loaded. It asks as the card's picture does,
    // so Glide loads it once for both.
    fun image(url: String, answer: (Int, Int) -> Unit) {
        pictures.loadImage(url, object : DivImageDownloadCallback() {
            override fun onSuccess(image: DivCachedImage) {
                val drawable = (image as? DivCachedImage.Drawable)?.drawable
                val bitmap = (image as? DivCachedImage.Bitmap)?.bitmap ?: (drawable as? BitmapDrawable)?.bitmap
                answer(bitmap?.width ?: drawable!!.intrinsicWidth, bitmap?.height ?: drawable!!.intrinsicHeight)
            }
            override fun onError(e: Throwable?) = answer(0, 0)
        })
    }
}

// A select's text stands in the middle of its box, as in a browser: a card's select has no field for it.
private object Middle : DivExtensionHandler {
    override fun matches(div: DivBase) = div.extensions?.any { it.id == "pronto-middle" } == true
    override fun bindView(divView: Div2View, expressionResolver: ExpressionResolver, view: View, div: DivBase) {
        (view as? TextView)?.run { gravity = gravity and Gravity.HORIZONTAL_GRAVITY_MASK or Gravity.CENTER_VERTICAL }
    }
    override fun unbindView(divView: Div2View, expressionResolver: ExpressionResolver, view: View, div: DivBase) {}
}

// Around the layers, which nothing scrolls: a finger that moves on one is no tap, unless what it moves on scrolls.
private class Still(context: Context) : FrameLayout(context) {
    private var down: MotionEvent? = null

    override fun onInterceptTouchEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_DOWN) down = if (scrolls(this, event.rawX, event.rawY)) null else MotionEvent.obtain(event)
        val from = down ?: return false
        return hypot(event.x - from.x, event.y - from.y) > ViewConfiguration.get(context).scaledTouchSlop
    }

    // What was taken from the layer goes nowhere: the page below is not touched.
    override fun onTouchEvent(event: MotionEvent) = event.actionMasked != MotionEvent.ACTION_DOWN

    private fun scrolls(view: View, x: Float, y: Float): Boolean {
        val at = IntArray(2).also(view::getLocationOnScreen)
        if (!view.isShown || x < at[0] || y < at[1] || x > at[0] + view.width || y > at[1] + view.height) return false
        return view.canScrollVertically(1) || view.canScrollVertically(-1) || view is ViewGroup && view.children.any { scrolls(it, x, y) }
    }
}

// A picture the program ships is read from the APK, with no network; any other, or one the APK lacks, from its address.
// Each method is written out: `by` does not delegate a Java interface's default methods.
private class Pictures(private val activity: AppCompatActivity, private val base: String) : DivImageLoader {
    private val glide = GlideDivImageLoader(activity)

    init {
        if (!LaunchPolicy.driven(activity)) quietGlide(activity)
        // Glide keeps what it decoded across an update, and a packaged picture's address does not say its bytes changed.
        val installed = activity.packageManager.getPackageInfo(activity.packageName, 0).lastUpdateTime
        Glide.with(activity).applyDefaultRequestOptions(RequestOptions().signature(ObjectKey(installed)))
    }

    private fun source(url: String): String {
        val asset = Uri.decode(shippedAsset(base, url) ?: return url)
        return try { activity.assets.open(asset).close(); "file:///android_asset/$asset" } catch (_: FileNotFoundException) { url }
    }

    override fun hasSvgSupport() = glide.hasSvgSupport()
    override fun needLimitBitmapSize() = glide.needLimitBitmapSize()
    override fun loadImage(url: String, callback: DivImageDownloadCallback): LoadReference {
        if (!Drawn.asked(url)) return glide.loadImage(source(url), callback)
        var load: LoadReference? = null
        val drawing = activity.lifecycleScope.launch {
            val file = withContext(Dispatchers.IO) { Drawn.file(activity, base, url) }
            if (file == null) callback.onError(null) else load = glide.loadImage(Uri.fromFile(file).toString(), callback)
        }
        return LoadReference { drawing.cancel(); load?.cancel() }
    }
    override fun loadImage(url: String, view: ImageView): LoadReference = glide.loadImage(source(url), view)
    override fun loadAnimatedImage(url: String, callback: DivImageDownloadCallback): LoadReference = glide.loadAnimatedImage(source(url), callback)
}

class SceneAdapter(private val context: Context) : DivCustomContainerViewAdapter {
    override fun isCustomTypeSupported(type: String) = type == "pronto-scene"

    override fun createView(div: DivCustom, divView: Div2View, expressionResolver: ExpressionResolver, path: DivStatePath): View =
        SceneView(context).also { it.bind(div.customProps ?: JSONObject()) }

    override fun bindView(view: View, div: DivCustom, divView: Div2View, expressionResolver: ExpressionResolver, path: DivStatePath) {
        (view as SceneView).bind(div.customProps ?: JSONObject())
    }

    override fun release(view: View, div: DivCustom) {
        (view as SceneView).stopSounds()
    }
}
