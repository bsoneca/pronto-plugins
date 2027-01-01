package __APPLICATION_ID__

/**
 * What the device's log holds. A debug or rehearsal build's (`driven`) has the page's console and each exception whole. A release's has
 * neither's text: that an error was logged, and an exception's class and place. Every Log call that has an exception goes through here.
 */
object DeviceLog {
    fun line(driven: Boolean, level: String, text: String): String? = when {
        driven -> "$level: $text"
        level == "error" -> "error: the page logged one (a debug build shows its text)"
        else -> null
    }

    fun failure(driven: Boolean, what: String, e: Throwable): String =
        if (driven) "$what\n${e.stackTraceToString()}" else "$what: ${e.javaClass.simpleName} at ${e.stackTrace.firstOrNull()}"
}
