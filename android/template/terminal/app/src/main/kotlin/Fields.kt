package __APPLICATION_ID__

// Whose text a field shows. It is the person's while they type and the page's otherwise: a card compiled before
// the page had the last keystroke still holds the older value. So each input sent to the page is counted, each
// card says how many the page had heard (display.js, pronto_heard), and an older card's value is not taken.
class Fields {
    private class Field(var text: String, var last: Int = 0)
    private val fields = HashMap<String, Field>()
    private var sent = 0

    // A card made after the page heard so many inputs holds this value: whether the field is to show it.
    fun paged(name: String, value: String, heard: Int): Boolean {
        val field = fields[name]
        if (field == null) { fields[name] = Field(value); return true }
        if (heard < field.last || field.text == value) return false
        field.text = value
        return true
    }

    // The field's text is now this: whether a person typed it, so it is to be sent to the page, rather than the page having set it.
    fun typed(name: String, text: String): Boolean {
        val field = fields.getOrPut(name) { Field("") }
        if (field.text == text) return false
        field.text = text
        field.last = ++sent
        return true
    }
}
