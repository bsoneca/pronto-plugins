package __APPLICATION_ID__

import android.graphics.Rect
import android.view.View
import android.view.ViewGroup
import kotlin.math.roundToInt
import org.json.JSONArray
import org.json.JSONObject

// The page's position: sticky elements (compile.js, pronto_sticky): each is drawn in its place in the page and moved
// before every frame, so it keeps its distance from the window's top or foot and stays inside its parent.
class Sticky(window: View, private val page: () -> ViewGroup?) {
    private var marks = JSONArray()
    private var held = listOf<Pair<View, JSONObject>>()

    init {
        window.viewTreeObserver.addOnPreDrawListener { hold(); true }
    }

    // A new card's elements. The views of the last one may be drawn again as others, so each goes back first.
    fun show(card: JSONArray?) {
        for ((view) in held) {
            view.translationY = 0f
            view.translationZ = 0f
        }
        held = listOf()
        marks = card ?: JSONArray()
    }

    private fun hold() {
        val page = page() ?: return
        if (held.size < marks.length() || held.any { !it.first.isAttachedToWindow }) {
            held = (0 until marks.length()).map(marks::getJSONObject).mapNotNull { mark -> page.findViewWithTag<View>(mark.getString("id"))?.let { it to mark } }
        }
        val density = page.resources.displayMetrics.density
        fun box(view: View) = Rect(0, 0, view.width, view.height).also { page.offsetDescendantRectToMyCoords(view, it) }
        for ((view, mark) in held) {
            val own = box(view)
            val parent = box(view.parent as View)
            fun inset(side: String) = if (mark.has(side)) (mark.getDouble(side) * density).roundToInt() else null
            val by = shift(own.top, own.bottom, parent.top, parent.bottom, page.scrollY, page.height, inset("top"), inset("bottom")).toFloat()
            if (view.translationY != by) view.translationY = by
            // Over what comes after it in the page, with no shadow of its own for that.
            if (view.translationZ != 1f) { view.outlineProvider = null; view.translationZ = 1f }
        }
    }

    companion object {
        // How far a box of the page moves in a window this high that stands at `now`.
        fun shift(top: Int, bottom: Int, parentTop: Int, parentBottom: Int, now: Int, height: Int, fromTop: Int?, fromFoot: Int?): Int {
            val down = if (fromTop == null) 0 else (now + fromTop - top).coerceIn(0, maxOf(0, parentBottom - bottom))
            val up = if (fromFoot == null) 0 else (now + height - fromFoot - bottom).coerceIn(minOf(0, parentTop - top), 0)
            return if (down > 0) down else up
        }
    }
}
