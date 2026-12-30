package __APPLICATION_ID__

import org.junit.Assert.assertEquals
import org.junit.Test

// Where a box of the page is shown (Place.kt), in a window 100 high that stands at 200.
class PlaceTest {
    private fun at(block: String, top: Int, bottom: Int) = Place.of(block, top, bottom, 100, 200)

    @Test fun aBoxGoesToTheEdgeOrTheMiddleItIsAskedFor() {
        assertEquals(500, at("start", 500, 540))
        assertEquals(440, at("end", 500, 540))
        assertEquals(470, at("center", 500, 540))
    }

    @Test fun nearestMovesNoFurtherThanItMust() {
        assertEquals("in view", 200, at("nearest", 210, 290))
        assertEquals("above", 150, at("nearest", 150, 190))
        assertEquals("below", 240, at("nearest", 300, 340))
        assertEquals("higher than the window, above", 60, at("nearest", 10, 160))
        assertEquals("higher than the window, below", 280, at("nearest", 280, 500))
        assertEquals("all around the window", 200, at("nearest", 100, 400))
    }
}
