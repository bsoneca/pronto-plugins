package __APPLICATION_ID__

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class FieldsTest {
    @Test fun aCardOlderThanTheLastKeyDoesNotOverwriteIt() {
        val fields = Fields()
        fields.paged("name", "", 0)
        assertTrue(fields.typed("name", "g"))
        assertTrue(fields.typed("name", "gr"))
        assertFalse("made with g, while gr was on its way", fields.paged("name", "g", 1))
        assertFalse("the page agrees", fields.paged("name", "gr", 2))
        assertTrue("the page's own change, once it has heard every key", fields.paged("name", "GR", 2))
        assertFalse("the page's change is not typing", fields.typed("name", "GR"))
    }

    @Test fun oneFieldsTypingDoesNotHoldBackAnother() {
        val fields = Fields()
        fields.paged("name", "", 0)
        fields.paged("city", "", 0)
        fields.typed("name", "g")
        assertTrue(fields.paged("city", "Oslo", 0))
    }
}
