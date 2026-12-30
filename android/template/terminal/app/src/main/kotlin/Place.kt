package __APPLICATION_ID__

import android.graphics.Rect
import android.view.View
import android.view.ViewGroup
import kotlin.math.roundToInt
import org.json.JSONObject

// Where the page asks to be scrolled (display.js, pronto_scroll): to a height, or to an element drawn on it.
object Place {
    // The scroll position that shows a box of the page, in a window this high that stands at `now`.
    fun of(block: String, top: Int, bottom: Int, height: Int, now: Int): Int {
        val above = top < now
        val below = bottom > now + height
        val fits = bottom - top <= height
        return when (block) {
            "center" -> (top + bottom - height) / 2
            "end" -> bottom - height
            "nearest" -> if (above == below) now else if (above == fits) top else bottom - height
            else -> top
        }
    }

    // The request's place on the laid out page, in pixels. An element that is not on it leaves the reader where they are.
    fun of(request: JSONObject, page: ViewGroup): Int {
        val density = page.resources.displayMetrics.density
        val ids = request.optJSONArray("ids") ?: return (request.optInt("y") * density).roundToInt()
        val view = (0 until ids.length()).firstNotNullOfOrNull { page.findViewWithTag<View>(ids.getString(it)) } ?: return page.scrollY
        val box = Rect(0, 0, view.width, view.height)
        page.offsetDescendantRectToMyCoords(view, box)
        val top = box.top - page.paddingTop - (request.optInt("top") * density).roundToInt()
        val bottom = box.bottom - page.paddingTop + (request.optInt("bottom") * density).roundToInt()
        return of(request.optString("block"), top, bottom, page.height - page.paddingTop - page.paddingBottom, page.scrollY)
    }
}
