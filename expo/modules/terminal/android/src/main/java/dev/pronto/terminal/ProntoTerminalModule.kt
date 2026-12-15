package dev.pronto.terminal

import android.content.Context
import android.net.Uri
import androidx.activity.OnBackPressedCallback
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.widget.NestedScrollView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.yandex.div.DivDataTag
import com.yandex.div.core.Div2Context
import com.yandex.div.core.DivActionHandler
import com.yandex.div.core.DivConfiguration
import com.yandex.div.core.DivViewFacade
import com.yandex.div.core.expression.variables.DivVariableController
import com.yandex.div.core.view2.Div2View
import com.yandex.div.data.DivParsingEnvironment
import com.yandex.div.data.Variable
import com.yandex.div.glide.GlideDivImageLoader
import com.yandex.div.json.ParsingErrorLogger
import com.yandex.div.json.expressions.ExpressionResolver
import com.yandex.div2.DivAction
import com.yandex.div2.DivData
import expo.modules.kotlin.AppContext
import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition
import expo.modules.kotlin.viewevent.EventDispatcher
import expo.modules.kotlin.views.ExpoView
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import org.json.JSONObject

class ProntoTerminalModule : Module() {
    override fun definition() = ModuleDefinition {
        Name("ProntoTerminal")
        View(ProntoTerminalView::class) {
            Events("onEvent")
            Prop("programUri") { view: ProntoTerminalView, uri: String -> view.programUri = uri }
        }
    }
}

class ProntoTerminalView(context: Context, appContext: AppContext) : ExpoView(context, appContext) {
    override val shouldUseAndroidLayout = true
    private val onEvent by EventDispatcher()
    private var engine: TerminalEngine? = null
    private var frames: Job? = null
    private val back = object : OnBackPressedCallback(true) {
        override fun handleOnBackPressed() { engine?.back() }
    }
    var programUri: String? = null
        set(value) {
            if (field == value) return
            field = value
            if (isAttachedToWindow) start()
        }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        start()
    }

    override fun onDetachedFromWindow() {
        stop()
        super.onDetachedFromWindow()
    }

    private fun stop() {
        back.remove()
        frames?.cancel()
        engine?.close()
        engine = null
        removeAllViews()
    }

    private fun error(message: String) = onEvent(mapOf("type" to "error", "message" to message))

    private fun start() {
        stop()
        val uri = Uri.parse(programUri ?: return)
        val activity = appContext.currentActivity as? AppCompatActivity ?: return error("No host activity")
        // Only the packaged program can run. The URI selects its initial route, never code.
        if (uri.scheme != "asset" || uri.authority != "hello-android") return error("Unknown program")
        val base = "https://${uri.host}.invalid"
        val route = uri.buildUpon().scheme("https").authority("${uri.host}.invalid").build()
        val actor = uri.host!!
        lateinit var runtime: TerminalEngine
        runtime = TerminalEngine(activity, base, route.toString(), actor,
            onReload = { post { if (engine === runtime) start() } },
            onExit = {
                post {
                    if (engine === runtime) {
                        // RN's exitApp dispatches back again through this activity.
                        back.isEnabled = false
                        onEvent(mapOf("type" to "exit"))
                    }
                }
            },
            onOpen = { post { if (engine === runtime) error("External navigation is unavailable") } })
        engine = runtime
        activity.onBackPressedDispatcher.addCallback(activity, back)
        val fields = DivVariableController()
        val configuration = DivConfiguration.Builder(GlideDivImageLoader(activity))
            .divVariableController(fields)
            .actionHandler(object : DivActionHandler() {
                override fun handleAction(action: DivAction, view: DivViewFacade, resolver: ExpressionResolver): Boolean {
                    val url = action.url?.evaluate(resolver) ?: return false
                    if (url.scheme != "pronto") return false
                    val id = url.lastPathSegment ?: return false
                    when (url.host) {
                        "tap" -> runtime.tap("click", id)
                        "contextmenu" -> runtime.tap("contextmenu", id)
                        else -> return false
                    }
                    return true
                }
            }).build()
        val div = Div2View(Div2Context(activity, configuration, lifecycleOwner = activity))
        val scroll = NestedScrollView(context).apply {
            isFillViewport = true
            addView(div)
            addOnLayoutChangeListener { _, l, t, r, b, oldL, oldT, oldR, oldB ->
                if (r - l != oldR - oldL || b - t != oldB - oldT) {
                    val density = resources.displayMetrics.density
                    runtime.resize(((r - l) / density).toInt(), ((b - t) / density).toInt())
                }
            }
        }
        fun applyInsets(insets: WindowInsetsCompat) {
            val safe = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.ime())
            scroll.setPadding(safe.left, safe.top, safe.right, safe.bottom)
        }
        ViewCompat.getRootWindowInsets(this)?.let(::applyInsets)
        ViewCompat.setOnApplyWindowInsetsListener(scroll) { _, insets ->
            applyInsets(insets)
            insets
        }
        addView(scroll, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        val shown = mutableMapOf<String, String>()
        frames = activity.lifecycleScope.launch {
            activity.repeatOnLifecycle(Lifecycle.State.STARTED) {
                back.isEnabled = true
                launch { runtime.failure.collect { if (it != null) error(it.toString()) } }
                runtime.tree.collect { json ->
                    if (json.isEmpty()) return@collect
                    val card = JSONObject(json)
                    // DivKit reuses inputs across cards. Keep one binding per field and
                    // don't echo programmatic resets to the handler as fresh typing.
                    val variables = card.optJSONArray("variables")
                    card.remove("variables")
                    for (i in 0 until (variables?.length() ?: 0)) {
                        val variable = variables!!.getJSONObject(i)
                        val name = variable.getString("name")
                        val value = variable.optString("value")
                        if (shown.put(name, value) == value) continue
                        if (fields.isDeclared(name)) fields.get(name)?.set(value)
                        else {
                            val field = Variable.StringVariable(name, value)
                            field.addObserver { changed ->
                                val text = changed.getValue().toString()
                                if (shown.put(name, text) != text) runtime.input(name.removePrefix("v_"), text)
                            }
                            fields.declare(field)
                        }
                    }
                    div.setData(DivData(DivParsingEnvironment(ParsingErrorLogger.LOG), card), DivDataTag("screen"))
                }
            }
        }
        runtime.start()
    }
}
