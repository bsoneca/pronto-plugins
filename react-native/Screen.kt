package __APPLICATION_ID__

import android.app.Application
import android.content.res.Configuration
import android.graphics.Typeface
import android.net.Uri
import android.os.Bundle
import android.view.View
import android.widget.FrameLayout
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.OneShotPreDrawListener
import androidx.core.view.WindowCompat
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.lifecycleScope
import com.facebook.common.executors.UiThreadImmediateExecutorService
import com.facebook.common.references.CloseableReference
import com.facebook.datasource.BaseDataSubscriber
import com.facebook.datasource.DataSource
import com.facebook.drawee.backends.pipeline.Fresco
import com.facebook.imagepipeline.image.CloseableImage
import com.facebook.imagepipeline.request.ImageRequest
import com.facebook.react.ReactPackage
import com.facebook.react.bridge.Promise
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.bridge.ReactContextBaseJavaModule
import com.facebook.react.bridge.ReactMethod
import com.facebook.react.common.assets.ReactFontManager
import com.facebook.react.defaults.DefaultNewArchitectureEntryPoint
import com.facebook.react.defaults.DefaultReactHost
import com.facebook.react.shell.MainReactPackage
import com.facebook.react.soloader.OpenSourceMergedSoMapping
import com.facebook.react.uimanager.SimpleViewManager
import com.facebook.react.uimanager.ThemedReactContext
import com.facebook.react.uimanager.annotations.ReactProp
import com.facebook.react.views.scroll.ReactScrollView
import com.facebook.soloader.SoLoader
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

private fun fonts(context: android.content.Context) =
    context.assets.open("terminal-fonts.json").bufferedReader().use { JSONObject(it.readText()) }

class TerminalApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        SoLoader.init(this, OpenSourceMergedSoMapping)
        DefaultNewArchitectureEntryPoint.load()
        // React Native picks a weight among a family's files, never along a variable font's axis: each
        // weight is a family of its own, "<family>-<weight>", which index.js names.
        val fonts = fonts(this)
        for (family in fonts.keys()) for (weight in 100..900 step 100) {
            val face = Typeface.Builder(assets, fonts.getString(family)).setFontVariationSettings("'wght' $weight").build()
            ReactFontManager.getInstance().addCustomFont("$family-$weight", face ?: Typeface.DEFAULT)
        }
    }
}

// The page's cards, drawn by React Native: Hermes owns the React tree only, QuickJS the DOM, handlers and storage.
// It stands in for the Android template's Screen.kt, whose DivKit draws the same cards.
class Screen(
    private val activity: AppCompatActivity,
    private val base: String,
    private val onGesture: (Uri) -> Unit,
    private val onInput: (String, String) -> Unit,
    private val onDrawn: () -> Unit,
) {
    private val host = DefaultReactHost.getDefaultReactHost(activity.applicationContext, listOf(MainReactPackage(), TerminalPackage()),
        jsBundleAssetPath = "index.android.bundle", jsRuntimeFactory = null, useDevSupport = false)
    private val surface = host.createSurface(activity, "Pronto", Bundle().apply {
        putString("base", base)
        putStringArray("fonts", fonts(activity).keys().asSequence().toList().toTypedArray())
    })
    // React lays its own view out whole, so the insets' padding goes on a parent.
    val view = FrameLayout(activity).apply { addView(requireNotNull(surface.view)) }
    val scrollY get() = view.findViewWithTag<View>("pronto-page")?.scrollY ?: 0
    // The number of the page's last scroll request met.
    var scrollMet = 0
        private set
    private var card = ""
    private val sticky = Sticky(view) { view.findViewWithTag("pronto-page") }

    init {
        current = this
        val night = activity.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
        WindowCompat.getInsetsController(activity.window, activity.window.decorView).isAppearanceLightStatusBars = !night
        surface.start()
        activity.lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onResume(owner: LifecycleOwner) = host.onHostResume(activity)
            override fun onPause(owner: LifecycleOwner) = host.onHostPause(activity)
            override fun onDestroy(owner: LifecycleOwner) {
                if (current === this@Screen) current = null
                surface.stop()
                host.onHostDestroy(activity)
            }
        })
    }

    fun show(card: JSONObject) {
        this.card = card.toString()
        send()
        // Sent is counted as well as drawn, so the driver never takes a card on its way for a still screen.
        onDrawn()
    }

    fun send() {
        if (card.isNotEmpty()) host.currentReactContext?.emitDeviceEvent("prontoFrame", card)
    }

    // A card is mounted: what sticks in it, and the place it asks for by number; a redraw with the same number leaves
    // the reader where they are.
    fun drawn(scroll: JSONObject, stuck: JSONArray) {
        sticky.show(stuck)
        val request = scroll.optInt("n")
        if (request == scrollMet) return onDrawn()
        // Once the new page is mounted and laid out, and before it is seen: React Native runs a scroll command from
        // JavaScript ahead of the mount of the same frame, on the page before.
        OneShotPreDrawListener.add(view) {
            view.findViewWithTag<ReactScrollView>("pronto-page")?.run {
                abortAnimation()
                val y = Place.of(scroll, this)
                if (scroll.optBoolean("smooth")) reactSmoothScrollTo(0, y) else scrollTo(0, y)
            }
            scrollMet = request
            onDrawn()
        }
        view.invalidate()
    }

    // An image's own width and height in pixels, 0 by 0 when it cannot be loaded: from the APK when the app ships it
    // (index.js, useImage), else from its address. React Native's pictures share Fresco's cache with it.
    fun image(url: String, answer: (Int, Int) -> Unit) {
        val shipped = shippedAsset(base, url)?.takeIf { runCatching { activity.assets.open(Uri.decode(it)).close() }.isSuccess }
        val source = ImageRequest.fromUri(if (shipped != null) "asset:///$shipped" else url)
        Fresco.getImagePipeline().fetchDecodedImage(source, null).subscribe(object : BaseDataSubscriber<CloseableReference<CloseableImage>>() {
            override fun onNewResultImpl(from: DataSource<CloseableReference<CloseableImage>>) {
                if (!from.isFinished) return
                from.result?.use { answer(it.get().width, it.get().height) } ?: answer(0, 0)
            }
            override fun onFailureImpl(from: DataSource<CloseableReference<CloseableImage>>) = answer(0, 0)
        }, UiThreadImmediateExecutorService.getInstance())
    }

    // The file of a picture drawn for a box (Drawn.kt), or null.
    fun drawing(url: String, answer: (String?) -> Unit) {
        activity.lifecycleScope.launch { answer(withContext(Dispatchers.IO) { Drawn.file(activity, base, url) }?.let { Uri.fromFile(it).toString() }) }
    }

    fun gesture(url: String) = onGesture(Uri.parse(url))

    fun input(variable: String, value: String) = onInput(variable.removePrefix("v_"), value)

    companion object {
        // The React host outlives an activity (a reload recreates it), so its module asks for the screen there is.
        var current: Screen? = null
            private set
    }
}

private class TerminalPackage : ReactPackage {
    override fun createNativeModules(context: ReactApplicationContext) = listOf(TerminalModule(context))
    override fun createViewManagers(context: ReactApplicationContext) = listOf(SceneManager())
}

class TerminalModule(context: ReactApplicationContext) : ReactContextBaseJavaModule(context) {
    override fun getName() = "ProntoTerminal"
    private fun screen(act: (Screen?) -> Unit) = reactApplicationContext.runOnUiQueueThread { act(Screen.current) }
    @ReactMethod fun drawing(url: String, answer: Promise) = screen { screen ->
        screen?.drawing(url) { if (it != null) answer.resolve(it) else answer.reject("pronto", "the picture was not drawn") }
    }
    @ReactMethod fun ready() = screen { it?.send() }
    @ReactMethod fun drawn(scroll: String, stuck: String) = screen { it?.drawn(JSONObject(scroll), JSONArray(stuck)) }
    @ReactMethod fun gesture(url: String) = screen { it?.gesture(url) }
    @ReactMethod fun input(variable: String, value: String) = screen { it?.input(variable, value) }
}

class SceneManager : SimpleViewManager<SceneView>() {
    override fun getName() = "ProntoScene"
    override fun createViewInstance(context: ThemedReactContext) = SceneView(context)
    @ReactProp(name = "scene") fun setScene(view: SceneView, scene: String?) = view.bind(JSONObject(scene ?: "{}"))
}
