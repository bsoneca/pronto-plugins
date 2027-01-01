package __APPLICATION_ID__

import android.util.Log

/**
 * What the hosts write to the device's log, and the one file that may name it. A debug or rehearsal build's (`driven`) has the page's console
 * and each exception whole. A release's has neither's text: that an error was logged, and an exception's class and place. A text given to
 * `info`, `warn` or `error` alone is the same in both, so it holds the host's own words; `name` adds one of the page's to a debug build's.
 */
object DeviceLog {
    // Log's level for errors, for a library that is told from which one to write.
    const val ERRORS = Log.ERROR
    private const val TAG = "pronto"

    fun info(text: String) { Log.i(TAG, text) }
    fun warn(text: String) { Log.w(TAG, text) }
    fun error(text: String) { Log.e(TAG, text) }

    // Given the exception, Log writes its whole trace; it cuts a text of its own at about 4 KB.
    fun warn(driven: Boolean, what: String, e: Throwable) { Log.w(TAG, failure(driven, what, e), e.takeIf { driven }) }
    fun error(driven: Boolean, what: String, e: Throwable) { Log.e(TAG, failure(driven, what, e), e.takeIf { driven }) }

    fun page(driven: Boolean, level: String, text: String) { line(driven, level, text)?.let(::info) }

    fun name(driven: Boolean, name: String): String = if (driven) " $name" else ""

    fun line(driven: Boolean, level: String, text: String): String? = when {
        driven -> "$level: $text"
        level == "error" -> "error: the page logged one (a debug build shows its text)"
        else -> null
    }

    // The exception's own words are in a debug build's line too: Log leaves out the trace of a host that was not found.
    fun failure(driven: Boolean, what: String, e: Throwable): String =
        if (driven) "$what: $e" else "$what: ${e.javaClass.simpleName} at ${e.stackTrace.firstOrNull()}"
}
