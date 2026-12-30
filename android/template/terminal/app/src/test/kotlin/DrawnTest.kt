package __APPLICATION_ID__

import org.junit.Assert.assertEquals
import org.junit.Test

class DrawnTest {
    private val wide = 80f to 20f

    @Test
    fun aPictureIsSizedAndPlacedInItsBoxAsCssSays() {
        assertEquals(listOf(0f, 7f, 24f, 6f), Drawn.place(24f, 20f, wide, "contain", "50p", "50p"))
        assertEquals(listOf(-56f, 0f, 80f, 20f), Drawn.place(24f, 20f, wide, "cover", "100p", "0p"))
        assertEquals(listOf(16f, 13f, 104f, 26f), Drawn.place(400f, 52f, wide, "0x26", "16", "50p"))
        assertEquals(listOf(310f, 0f, 40f, 10f), Drawn.place(350f, 52f, wide, "40x0", "100p", "0"))
        assertEquals(listOf(0f, 32f, 80f, 20f), Drawn.place(100f, 52f, wide, "0x0", "0", "100p"))
    }
}
