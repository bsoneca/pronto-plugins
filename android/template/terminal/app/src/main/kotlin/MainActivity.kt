package __APPLICATION_ID__

import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.graphics.Typeface
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.util.Log
import android.view.WindowManager
import android.widget.TextView
import javax.crypto.SecretKey
import androidx.activity.addCallback
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.core.widget.NestedScrollView
import androidx.lifecycle.lifecycleScope
import com.yandex.div.DivDataTag
import com.yandex.div.core.Div2Context
import com.yandex.div.core.DivActionHandler
import com.yandex.div.core.DivConfiguration
import com.yandex.div.core.DivViewFacade
import com.yandex.div.core.expression.variables.DivVariableController
import com.yandex.div.core.font.DivVariableTypefaceProvider
import com.yandex.div.core.view2.Div2View
import com.yandex.div.data.DivParsingEnvironment
import com.yandex.div.data.Variable
import com.yandex.div.glide.GlideDivImageLoader
import com.yandex.div.json.ParsingErrorLogger
import com.yandex.div.json.expressions.ExpressionResolver
import com.yandex.div2.DivAction
import com.yandex.div2.DivData
import kotlinx.coroutines.launch
import org.json.JSONObject

// Only the permission-protected debug/rehearsal subclass accepts scenario options.
open class MainActivity : AppCompatActivity() {
    open val scenario = false
    private lateinit var divView: Div2View
    private var engine: TerminalEngine? = null
    private val shown = HashMap<String, String>()
    // A field's variable lives here, not in a card: a redraw is a new card, and DivKit's reused
    // input keeps typing into the variable it was first bound to. So that variable is one that
    // outlives every card, and what a person types reaches the page from it.
    private val fields = DivVariableController()
    // How many times the screen was drawn: a driver waits until it stops changing before a tap,
    // since a tap across a redraw lands on a view that is gone.
    @Volatile var frames = 0
        private set
    // A debug build started with `browser standin` hands no page to a real browser: it keeps the
    // addresses for its driver, whose scenario runner plays the browser and sends the link back.
    private var standIn = false
    private val trips = mutableListOf<String>()
    @Synchronized fun takeTrips(): List<String> = trips.toList().also { trips.clear() }
    @Synchronized private fun trip(url: String) { trips.add(url) }
    private var base = ""
    private lateinit var scroll: NestedScrollView
    // Whether the page asked for the whole screen (<html data-display="fullscreen">, display.js): the system
    // bars are then hidden (a swipe shows them for a moment), the page draws into a cutout's short edges, and
    // only the cutout and the keyboard are kept clear. A page that does not ask is drawn inside the bars.
    private var fullscreen = false
    // The page's viewport last sent to the terminal, in dp: what the screen leaves it once the insets are clear.
    private var viewport = Pair(0, 0)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // The debug build is debuggable; the rehearsal build, the release's code, says it answers the driver (build.gradle.kts).
        val debug = applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0 || getString(R.string.pronto_driver) == "on"
        val options = intent.takeIf { debug && scenario }
        val configured = getString(R.string.pronto_base).trimEnd('/')
        base = LaunchPolicy.base(configured, options?.getStringExtra("base")) ?: run { finish(); return }
        standIn = options?.getStringExtra("browser") == "standin"
        // Opened by a link to the app's own origin (an App Link), it starts where the link points.
        val path = ownPath(intent.data) ?: options?.getStringExtra("path") ?: "/"
        val actor = options?.getStringExtra("actor") ?: "me"

        val fonts = assets.open("terminal-fonts.json").bufferedReader().use { JSONObject(it.readText()) }
        val configuration = DivConfiguration.Builder(GlideDivImageLoader(this))
            .additionalTypefaceProviders(fonts.keys().asSequence().associateWith { family ->
                object : DivVariableTypefaceProvider(this@MainActivity) {
                    override val typeface: Typeface by lazy { Typeface.Builder(assets, fonts.getString(family)).build() ?: Typeface.DEFAULT }
                }
            })
            .divVariableController(fields)
            .divCustomContainerViewAdapter(SceneAdapter(this))
            .actionHandler(object : DivActionHandler() {
                override fun handleAction(action: DivAction, view: DivViewFacade, resolver: ExpressionResolver): Boolean {
                    val url = action.url?.evaluate(resolver) ?: return super.handleAction(action, view, resolver)
                    if (url.scheme != "pronto") return super.handleAction(action, view, resolver)
                    gesture(url)
                    return true
                }
            })
            .build()
        divView = Div2View(Div2Context(this, configuration, lifecycleOwner = this))
        // The host scrolls, so a screen is a plain container: a DivKit gallery
        // is a RecyclerView, whose recycled inputs keep typing into the
        // variable of the field they were bound to before a redraw.
        scroll = NestedScrollView(this).apply { isFillViewport = true; addView(divView) }
        WindowCompat.setDecorFitsSystemWindows(window, false)
        ViewCompat.setOnApplyWindowInsetsListener(scroll) { view, insets ->
            val kept = if (fullscreen) WindowInsetsCompat.Type.displayCutout() else WindowInsetsCompat.Type.systemBars()
            val clear = insets.getInsets(kept or WindowInsetsCompat.Type.ime())
            view.setPadding(clear.left, clear.top, clear.right, clear.bottom)
            WindowInsetsCompat.CONSUMED
        }
        // A rotation, a keyboard or the bars coming and going: the page is told its new viewport.
        scroll.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> sendViewport() }
        setContentView(scroll)

        // An app that asks for an unlock (android.json's "unlock": "biometric") starts its terminal
        // only once one strong-biometric prompt opened its storage's key; a refusal or a lost key
        // is said on the screen and the terminal never starts.
        if (getString(R.string.pronto_unlock) == "biometric") {
            lifecycleScope.launch {
                val key = try {
                    Unlock.open(this@MainActivity, applicationInfo.loadLabel(packageManager).toString())
                } catch (e: Locked) {
                    Log.w("pronto", "PRONTO UNLOCK ${if (e.lost) "lost" else if (e.canceled) "canceled" else "refused"}: ${e.message}")
                    setContentView(TextView(this@MainActivity).apply { text = e.message; setPadding(48, 48, 48, 48) })
                    return@launch
                }
                Log.i("pronto", "PRONTO UNLOCK opened")
                startTerminal(path, actor, key)
            }
        } else {
            startTerminal(path, actor, null)
        }
    }

    private fun startTerminal(path: String, actor: String, key: SecretKey?) {
        val started = TerminalEngine(this, base, "$base$path", actor, { runOnUiThread { recreate() } }, { runOnUiThread { finish() } }, { url -> runOnUiThread { open(url) } }, key)
        engine = started
        lifecycleScope.launch { started.tree.collect { if (it.isNotEmpty()) show(JSONObject(it)) } }
        lifecycleScope.launch { started.failure.collect { if (it != null) Log.e("pronto", "the terminal stopped", it) } }
        started.start()
        sendViewport()
        onBackPressedDispatcher.addCallback(this) { started.back() }
        if (scenario) Driver.attach(this, started, divView)
    }

    private fun sendViewport() {
        val density = resources.displayMetrics.density
        val laid = scroll.width > 0
        val w = if (laid) scroll.width - scroll.paddingLeft - scroll.paddingRight else resources.displayMetrics.widthPixels
        val h = if (laid) scroll.height - scroll.paddingTop - scroll.paddingBottom else resources.displayMetrics.heightPixels
        val now = Pair((w / density).toInt(), (h / density).toInt())
        if (now == viewport) return
        viewport = now
        engine?.resize(now.first, now.second)
    }

    private fun display(full: Boolean) {
        if (full == fullscreen) return
        fullscreen = full
        val bars = WindowCompat.getInsetsController(window, window.decorView)
        if (full) {
            bars.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            bars.hide(WindowInsetsCompat.Type.systemBars())
        } else {
            bars.show(WindowInsetsCompat.Type.systemBars())
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            window.attributes = window.attributes.apply {
                layoutInDisplayCutoutMode = if (full) WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES else WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_DEFAULT
            }
        }
        Log.i("pronto", "PRONTO DISPLAY ${if (full) "fullscreen" else "standard"}")
        ViewCompat.requestApplyInsets(scroll)
    }

    // The driver's question: whether the bars are hidden, and the viewport the page was given.
    fun displayed(): String = "${if (fullscreen) "fullscreen" else "standard"} ${viewport.first}x${viewport.second}"

    private fun open(url: String) {
        if (standIn) { trip(url); return }
        try {
            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addCategory(Intent.CATEGORY_BROWSABLE))
        } catch (e: ActivityNotFoundException) {
            Log.e("pronto", "no browser takes $url", e)
        }
    }

    // A path of the app's own origin, or null: a link of any other origin is not the app's to open.
    private fun ownPath(link: Uri?): String? {
        val origin = Uri.parse(base)
        if (link == null || link.scheme != origin.scheme || link.host != origin.host || link.port != origin.port) return null
        return (link.encodedPath ?: "/") + (link.encodedQuery?.let { "?$it" } ?: "") + (link.encodedFragment?.let { "#$it" } ?: "")
    }

    // Back from the system browser: the activity is the one already running (singleTask), and the
    // link moves its page there, as a navigation the shell hears.
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        val link = intent.data ?: return
        if (ownPath(link) != null) engine?.link(link.toString())
    }

    private fun gesture(url: Uri) {
        val id = url.lastPathSegment ?: return
        when (url.host) {
            "tap" -> engine?.tap("click", id)
            "contextmenu" -> engine?.tap("contextmenu", id)
            // A ticked hatch's held control: a finger down on it, and lifted.
            "press" -> engine?.tap("pointerdown", id)
            "release" -> engine?.tap("pointerup", id)
        }
    }

    // The card names its fields' variables and the page's values; they are this screen's, so a
    // value the page changed (a form's reset) is set here, and one a person typed is already there.
    private fun show(card: JSONObject) {
        val variables = card.optJSONArray("variables")
        card.remove("variables")
        display(card.optString("pronto_display") == "fullscreen")
        card.remove("pronto_display")
        for (i in 0 until (variables?.length() ?: 0)) {
            val v = variables!!.getJSONObject(i)
            val name = v.getString("name")
            val value = v.optString("value")
            if (!fields.isDeclared(name)) {
                shown[name] = value
                val field = Variable.StringVariable(name, value)
                field.addObserver { changed ->
                    val now = changed.getValue().toString()
                    if (shown[name] != now) {
                        shown[name] = now
                        engine?.input(name.removePrefix("v_"), now)
                    }
                }
                fields.declare(field)
            } else if (shown[name] != value) {
                shown[name] = value
                fields.get(name)?.set(value)
            }
        }
        divView.setData(DivData(DivParsingEnvironment(ParsingErrorLogger.LOG), card), DivDataTag("screen"))
        frames++
    }

    override fun onStart() {
        super.onStart()
        engine?.audio?.foreground(true)
    }

    override fun onStop() {
        engine?.audio?.foreground(false)
        super.onStop()
    }

    override fun onDestroy() {
        if (scenario) Driver.detach()
        engine?.close()
        engine = null
        super.onDestroy()
    }
}
