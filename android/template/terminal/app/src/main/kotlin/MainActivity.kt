package __APPLICATION_ID__

import android.content.ActivityNotFoundException
import android.content.Intent
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import android.widget.TextView
import java.io.File
import java.io.IOException
import java.util.UUID
import javax.crypto.SecretKey
import androidx.activity.addCallback
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.FileProvider
import androidx.core.graphics.ColorUtils
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.lifecycleScope
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONObject

// Only the permission-protected debug/rehearsal subclass accepts scenario options.
open class MainActivity : AppCompatActivity() {
    open val scenario = false
    private var engine: TerminalEngine? = null
    // How many times the screen was drawn: a driver waits until it stops changing before a tap,
    // since a tap across a redraw lands on a view that is gone.
    @Volatile var frames = 0
        private set
    // Whether the screen shows the page as it is now: a card still being made or drawn may enable the button a driver is about to tap.
    suspend fun settled(): Boolean = engine?.card()?.let { it == screen.shown } ?: false
    // A debug build started with `browser standin` hands no page to a real browser: it keeps the
    // addresses for its driver, whose scenario runner plays the browser and sends the link back.
    private var standIn = false
    private val trips = mutableListOf<String>()
    @Synchronized fun takeTrips(): List<String> = trips.toList().also { trips.clear() }
    @Synchronized private fun trip(url: String) { trips.add(url) }
    private var base = ""
    private lateinit var screen: Screen
    // Whether the page asked for the whole screen (<html data-display="fullscreen">, display.js): the system
    // bars are then hidden (a swipe shows them for a moment), the page draws into a cutout's short edges, and
    // only the cutout and the keyboard are kept clear. A page that does not ask is drawn inside the bars.
    private var fullscreen = false
    private var canvas: Int? = null
    private val documents by lazy { File(cacheDir, "documents") }
    // One PDF at a time, from clearing the folder to handing the file over: a second must not clear it under the first.
    private val showing = Mutex()
    // The page's viewport last sent to the terminal, in dp: what the screen leaves it once the insets are clear.
    private var viewport = Pair(0, 0)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val options = intent.takeIf { LaunchPolicy.driven(this) && scenario }
        val configured = getString(R.string.pronto_base).trimEnd('/')
        base = LaunchPolicy.base(configured, options?.getStringExtra("base")) ?: run { finish(); return }
        standIn = options?.getStringExtra("browser") == "standin"
        // Opened by a link to the app's own origin (an App Link), it starts where the link points.
        val path = ownPath(intent.data) ?: options?.getStringExtra("path") ?: "/"
        val actor = options?.getStringExtra("actor") ?: "me"

        screen = Screen(this, base, ::gesture, { id, value -> tellScroll(); engine?.input(id, value) }, { frames++ })
        WindowCompat.setDecorFitsSystemWindows(window, false)
        ViewCompat.setOnApplyWindowInsetsListener(screen.view) { view, insets ->
            // The cutout too: the status bar can be shorter than it, and on its side a phone has no bar over it.
            val bars = if (fullscreen) 0 else WindowInsetsCompat.Type.systemBars()
            val clear = insets.getInsets(bars or WindowInsetsCompat.Type.displayCutout() or WindowInsetsCompat.Type.ime())
            view.setPadding(clear.left, clear.top, clear.right, clear.bottom)
            WindowInsetsCompat.CONSUMED
        }
        // A rotation, a keyboard or the bars coming and going: the page is told its new viewport.
        screen.view.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> sendViewport() }
        setContentView(screen.view)

        // An app that asks for an unlock (android.json's "unlock": "biometric") starts its terminal
        // only once one strong-biometric prompt opened its storage's key; a refusal or a lost key
        // is said on the screen and the terminal never starts.
        if (getString(R.string.pronto_unlock) == "biometric") {
            lifecycleScope.launch {
                val key = try {
                    Unlock.open(this@MainActivity, applicationInfo.loadLabel(packageManager).toString())
                } catch (e: Exception) {
                    ensureActive()
                    val locked = e as? Locked
                    DeviceLog.warn(LaunchPolicy.driven(this@MainActivity), "PRONTO UNLOCK ${if (locked?.lost == true) "lost" else if (locked?.canceled == true) "canceled" else "refused"}", e)
                    setContentView(TextView(this@MainActivity).apply { text = e.message ?: e.javaClass.simpleName; setPadding(48, 48, 48, 48) })
                    return@launch
                }
                DeviceLog.info("PRONTO UNLOCK opened")
                startTerminal(path, actor, key)
            }
        } else {
            startTerminal(path, actor, null)
        }
    }

    private fun startTerminal(path: String, actor: String, key: SecretKey?) {
        documents.deleteRecursively()
        val started = TerminalEngine(this, base, "$base$path", actor, { runOnUiThread { recreate() } }, { runOnUiThread { finish() } }, { url -> runOnUiThread { open(url) } },
            { pdf -> runOnUiThread { showPdf(pdf) } },
            { url, answer -> runOnUiThread { if (!isDestroyed) screen.image(url, answer) } }, key)
        engine = started
        lifecycleScope.launch { started.tree.collect { if (it.isNotEmpty()) show(JSONObject(it)) } }
        lifecycleScope.launch { started.failure.collect { if (it != null) DeviceLog.error(LaunchPolicy.driven(this@MainActivity), "the terminal stopped", it) } }
        started.start()
        sendViewport()
        onBackPressedDispatcher.addCallback(this) { tellScroll(); started.back() }
        if (scenario) Driver.attach(this, started, screen.view)
    }

    private fun sendViewport() {
        val density = resources.displayMetrics.density
        val laid = screen.view.width > 0
        val w = if (laid) screen.view.width - screen.view.paddingLeft - screen.view.paddingRight else resources.displayMetrics.widthPixels
        val h = if (laid) screen.view.height - screen.view.paddingTop - screen.view.paddingBottom else resources.displayMetrics.heightPixels
        val now = Pair((w / density).toInt(), (h / density).toInt())
        if (now == viewport) return
        viewport = now
        engine?.resize(now.first, now.second)
    }

    // The page's own colour goes on behind the system bars, whose icons are dark over a light one.
    private fun canvas(color: Int) {
        if (color == canvas) return
        canvas = color
        screen.view.setBackgroundColor(color)
        val light = ColorUtils.calculateLuminance(color) > 0.5
        WindowCompat.getInsetsController(window, window.decorView).run {
            isAppearanceLightStatusBars = light
            isAppearanceLightNavigationBars = light
        }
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
        DeviceLog.info("PRONTO DISPLAY ${if (full) "fullscreen" else "standard"}")
        ViewCompat.requestApplyInsets(screen.view)
    }

    // The driver's question: whether the bars are hidden, and the viewport the page was given.
    fun displayed(): String = "${if (fullscreen) "fullscreen" else "standard"} ${viewport.first}x${viewport.second}"

    private fun open(url: String) {
        if (standIn) { trip(url); return }
        try {
            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addCategory(Intent.CATEGORY_BROWSABLE))
        } catch (e: ActivityNotFoundException) {
            DeviceLog.error(LaunchPolicy.driven(this), "no browser takes the address", e)
        }
    }

    // The viewer is another app, which reads the file through the provider; the file lasts until the next one or the next start.
    private fun showPdf(pdf: ByteArray) {
        val file = File(documents, "${UUID.randomUUID()}.pdf")
        lifecycleScope.launch { showing.withLock {
            try {
                withContext(Dispatchers.IO) { documents.deleteRecursively(); documents.mkdirs(); file.writeBytes(pdf) }
            } catch (e: IOException) {
                DeviceLog.error(LaunchPolicy.driven(this@MainActivity), "the PDF could not be written", e)
                return@launch
            }
            val view = Intent(Intent.ACTION_VIEW)
                .setDataAndType(FileProvider.getUriForFile(this@MainActivity, "$packageName.documents", file), "application/pdf")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            try {
                startActivity(view)
            } catch (e: ActivityNotFoundException) {
                DeviceLog.warn(LaunchPolicy.driven(this@MainActivity), "no app shows a PDF", e)
                startActivity(Intent.createChooser(view, null)) // the system says so, in the device's language
            }
        } }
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
        if (ownPath(link) == null) return
        tellScroll()
        engine?.link(link.toString())
    }

    // The page keeps the reader's place when it is left, so it is told before whatever may leave it.
    private fun tellScroll() {
        engine?.scrolled((screen.scrollY / resources.displayMetrics.density).roundToInt(), screen.scrollMet)
    }

    private fun gesture(url: Uri) {
        val id = url.lastPathSegment ?: return
        tellScroll()
        when (url.host) {
            "tap" -> engine?.tap("click", id)
            "contextmenu" -> engine?.tap("contextmenu", id)
            // A ticked hatch's held control: a finger down on it, and lifted.
            "press" -> engine?.tap("pointerdown", id)
            "release" -> engine?.tap("pointerup", id)
        }
    }

    private fun show(card: JSONObject) {
        display(card.optString("pronto_display") == "fullscreen")
        card.remove("pronto_display")
        canvas(Color.parseColor(card.remove("pronto_canvas") as String))
        screen.show(card)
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
