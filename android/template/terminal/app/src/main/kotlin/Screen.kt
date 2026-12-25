package __APPLICATION_ID__

import android.content.Context
import android.graphics.Typeface
import android.net.Uri
import android.view.View
import androidx.appcompat.app.AppCompatActivity
import androidx.core.widget.NestedScrollView
import com.yandex.div.DivDataTag
import com.yandex.div.core.Div2Context
import com.yandex.div.core.DivActionHandler
import com.yandex.div.core.DivConfiguration
import com.yandex.div.core.DivCustomContainerViewAdapter
import com.yandex.div.core.DivViewFacade
import com.yandex.div.core.expression.variables.DivVariableController
import com.yandex.div.core.font.DivVariableTypefaceProvider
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
import kotlinx.coroutines.Job
import org.json.JSONObject

// The page's cards, drawn by DivKit. Everything of the host that knows the renderer is here: MainActivity owns the
// window, the terminal and the links, and another renderer (react-native/) replaces this file alone.
class Screen(
    private val activity: AppCompatActivity,
    // An action of the drawn page: pronto://<kind>/<element id>.
    private val onGesture: (Uri) -> Unit,
    // A field's id and the value a person gave it; the job ends once the page has it.
    private val onInput: (String, String) -> Job?,
    private val onDrawn: () -> Unit,
) {
    // The scrolling page, padded by MainActivity to keep the insets clear.
    val view: NestedScrollView
    private val divView: Div2View
    private val shown = HashMap<String, String>()
    // A field's variable lives here, not in a card: a redraw is a new card, and DivKit's reused
    // input keeps typing into the variable it was first bound to. So that variable is one that
    // outlives every card, and what a person types reaches the page from it.
    private val fields = DivVariableController()

    init {
        val fonts = activity.assets.open("terminal-fonts.json").bufferedReader().use { JSONObject(it.readText()) }
        val configuration = DivConfiguration.Builder(GlideDivImageLoader(activity))
            .additionalTypefaceProviders(fonts.keys().asSequence().associateWith { family ->
                object : DivVariableTypefaceProvider(activity) {
                    override val typeface: Typeface by lazy { Typeface.Builder(activity.assets, fonts.getString(family)).build() ?: Typeface.DEFAULT }
                }
            })
            .divVariableController(fields)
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
        val variables = card.optJSONArray("variables")
        card.remove("variables")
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
                        onInput(name.removePrefix("v_"), now)
                    }
                }
                fields.declare(field)
            } else if (shown[name] != value) {
                shown[name] = value
                fields.get(name)?.set(value)
            }
        }
        divView.setData(DivData(DivParsingEnvironment(ParsingErrorLogger.LOG), card), DivDataTag("screen"))
        onDrawn()
    }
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
