package __APPLICATION_ID__

import android.app.Application
import android.graphics.Typeface
import android.os.Bundle
import android.widget.FrameLayout
import androidx.activity.addCallback
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.lifecycle.lifecycleScope
import com.facebook.react.ReactPackage
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.bridge.ReactContextBaseJavaModule
import com.facebook.react.bridge.ReactMethod
import com.facebook.react.common.assets.ReactFontManager
import com.facebook.react.defaults.DefaultNewArchitectureEntryPoint
import com.facebook.react.defaults.DefaultReactHost
import com.facebook.react.shell.MainReactPackage
import com.facebook.react.soloader.OpenSourceMergedSoMapping
import com.facebook.soloader.SoLoader
import kotlinx.coroutines.launch
import org.json.JSONObject

class TerminalApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        SoLoader.init(this, OpenSourceMergedSoMapping)
        DefaultNewArchitectureEntryPoint.load()
        val fonts = assets.open("terminal-fonts.json").bufferedReader().use { JSONObject(it.readText()) }
        for (family in fonts.keys()) {
            ReactFontManager.getInstance().addCustomFont(family, Typeface.createFromAsset(assets, fonts.getString(family)))
        }
    }
}

// Hermes owns the React tree only. QuickJS owns the DOM, handlers and storage.
class TerminalModule(private val context: ReactApplicationContext) : ReactContextBaseJavaModule(context) {
    override fun getName() = "ProntoTerminal"
    @ReactMethod fun ready() {
        context.runOnUiQueueThread { (context.currentActivity as? MainActivity)?.sendFrame() }
    }
    @ReactMethod fun gesture(kind: String, id: String) {
        context.runOnUiQueueThread { (context.currentActivity as? MainActivity)?.engine?.tap(kind, id) }
    }
}

class MainActivity : AppCompatActivity() {
    private val host by lazy {
        val bridge = object : ReactPackage {
            override fun createNativeModules(context: ReactApplicationContext) = listOf(TerminalModule(context))
            override fun createViewManagers(context: ReactApplicationContext) = emptyList<Nothing>()
        }
        DefaultReactHost.getDefaultReactHost(applicationContext, listOf(MainReactPackage(), bridge),
            jsBundleAssetPath = "index.android.bundle", jsRuntimeFactory = null, useDevSupport = false)
    }
    private val surface by lazy { host.createSurface(this, "Pronto", null) }
    lateinit var engine: TerminalEngine
        private set

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val base = getString(R.string.pronto_base).trimEnd('/')
        engine = TerminalEngine(this, base, "$base/", "me", { runOnUiThread { recreate() } },
            { runOnUiThread { finish() } }, { android.util.Log.w("pronto", "External links unsupported") })
        val root = requireNotNull(surface.view)
        val viewport = FrameLayout(this).apply { addView(root) }
        ViewCompat.setOnApplyWindowInsetsListener(viewport) { view, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.ime())
            view.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            WindowInsetsCompat.CONSUMED
        }
        setContentView(viewport)
        WindowCompat.getInsetsController(window, viewport).isAppearanceLightStatusBars = true
        surface.start()
        engine.start()
        root.addOnLayoutChangeListener { v, _, _, _, _, _, _, _, _ ->
            val d = resources.displayMetrics.density
            engine.resize(((v.width - v.paddingLeft - v.paddingRight) / d).toInt(),
                ((v.height - v.paddingTop - v.paddingBottom) / d).toInt())
        }
        lifecycleScope.launch { engine.tree.collect { sendFrame() } }
        lifecycleScope.launch { engine.failure.collect { if (it != null) throw it } }
        onBackPressedDispatcher.addCallback(this) { engine.back() }
    }

    fun sendFrame() {
        val frame = engine.tree.value
        if (frame.isNotEmpty()) host.currentReactContext?.emitDeviceEvent("prontoFrame", frame)
    }

    override fun onResume() {
        super.onResume()
        host.onHostResume(this)
        engine.audio.foreground(true)
    }

    override fun onPause() {
        engine.audio.foreground(false)
        host.onHostPause(this)
        super.onPause()
    }

    override fun onDestroy() {
        surface.stop()
        host.onHostDestroy(this)
        engine.close()
        super.onDestroy()
    }
}
