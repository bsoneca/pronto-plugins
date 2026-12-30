package __APPLICATION_ID__

import android.content.Context
import android.graphics.Typeface
import android.graphics.drawable.BitmapDrawable
import android.net.Uri
import android.view.View
import android.widget.ImageView
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.OneShotPreDrawListener
import androidx.core.widget.NestedScrollView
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
import com.yandex.div2.DivCustom
import com.yandex.div2.DivData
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
    // The scrolling page, padded by MainActivity to keep the insets clear.
    val view: NestedScrollView
    val scrollY get() = view.scrollY
    // The number of the page's last scroll request met.
    var scrollMet = 0
        private set
    private val pictures = Pictures(activity, base)
    private val divView: Div2View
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
        // The host scrolls, so a screen is a plain container: a DivKit gallery
        // is a RecyclerView, whose recycled inputs keep typing into the
        // variable of the field they were bound to before a redraw.
        view = NestedScrollView(activity).apply { isFillViewport = true; addView(divView) }
    }

    // The card names its fields' variables and the page's values; they are this screen's, so a
    // value the page changed (a form's reset) is set here, and one a person typed is already there.
    fun show(card: JSONObject) {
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
        divView.setData(DivData(DivParsingEnvironment(ParsingErrorLogger.LOG), card), DivDataTag("screen"))
        val request = scroll?.optInt("n") ?: scrollMet
        if (request != scrollMet) {
            // Once the new page is laid out, and before it is seen.
            OneShotPreDrawListener.add(view) {
                view.fling(0) // one still under way would carry the new page on
                val y = Place.of(scroll!!, view)
                if (scroll.optBoolean("smooth")) view.smoothScrollTo(0, y) else view.scrollTo(0, y)
                scrollMet = request
            }
            view.invalidate()
        }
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

// A picture the program ships is read from the APK, with no network; any other, or one the APK lacks, from its address.
// Each method is written out: `by` does not delegate a Java interface's default methods.
private class Pictures(private val context: Context, private val base: String) : DivImageLoader {
    private val glide = GlideDivImageLoader(context)

    init {
        // Glide keeps what it decoded across an update, and a packaged picture's address does not say its bytes changed.
        val installed = context.packageManager.getPackageInfo(context.packageName, 0).lastUpdateTime
        Glide.with(context).applyDefaultRequestOptions(RequestOptions().signature(ObjectKey(installed)))
    }

    private fun source(url: String): String {
        val asset = Uri.decode(shippedAsset(base, url) ?: return url)
        return if (runCatching { context.assets.open(asset).close() }.isSuccess) "file:///android_asset/$asset" else url
    }

    override fun hasSvgSupport() = glide.hasSvgSupport()
    override fun needLimitBitmapSize() = glide.needLimitBitmapSize()
    override fun loadImage(url: String, callback: DivImageDownloadCallback): LoadReference = glide.loadImage(source(url), callback)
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
