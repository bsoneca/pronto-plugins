package __APPLICATION_ID__

import org.junit.Assert.assertEquals
import org.junit.Test

class StickyTest {
    // A box 50 high at 100, in a parent from 80 to 1000, in a window 400 high.
    private fun shift(now: Int, top: Int? = null, foot: Int? = null, at: Int = 100) = Sticky.shift(at, at + 50, 80, 1000, now, 400, top, foot)

    @Test
    fun aHeaderStaysUnderTheWindowsTopUntilItsParentEnds() {
        assertEquals(0, shift(90, top = 10))
        assertEquals(110, shift(200, top = 10))
        assertEquals(850, shift(990, top = 10))
        assertEquals(0, shift(500))
    }

    @Test
    fun aBarAtTheFootRisesIntoTheWindowAndNoHigherThanItsParent() {
        assertEquals(-460, shift(0, foot = 10, at = 800))
        assertEquals(0, shift(500, foot = 10, at = 800))
        assertEquals(-20, Sticky.shift(100, 150, 80, 1000, 0, 60, null, 0))
    }
}
