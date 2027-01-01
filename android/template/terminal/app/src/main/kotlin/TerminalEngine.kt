package __APPLICATION_ID__

import android.content.Context
import android.icu.text.DateFormat
import android.icu.text.DisplayContext
import android.icu.text.NumberFormat
import android.icu.text.PluralRules
import android.icu.util.TimeZone
import android.icu.util.ULocale
import android.util.Log
import com.dokar.quickjs.QuickJs
import com.dokar.quickjs.binding.function
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileNotFoundException
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import java.util.Date
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong
import javax.crypto.SecretKey

object LaunchPolicy {
    private val local = Regex("https://(localhost|127\\.0\\.0\\.1|10\\.0\\.2\\.2):([1-9][0-9]{0,4})")

    fun base(configured: String, requested: String?): String? {
        val value = requested?.removeSuffix("/") ?: return configured
        if (value == configured) return configured
        val match = local.matchEntire(value) ?: return null
        return value.takeIf { match.groupValues[2].toInt() <= 65535 }
    }

    // File-safe and unambiguous, including for the adoption marker and software passkeys.
    fun partition(base: String, actor: String): String {
        val uri = URI(base)
        val scheme = uri.scheme.lowercase()
        val port = if (uri.port != -1) uri.port else if (scheme == "https") 443 else 80
        val origin = "$scheme://${uri.host.lowercase()}:$port"
        return digest("$origin\u0000$actor")
    }

    private fun digest(value: String) = MessageDigest.getInstance("SHA-256")
        .digest(value.toByteArray()).joinToString("") { "%02x".format(it) }

    // A release has only ever used its packaged origin and actor "me". Pin that
    // partition once so upgrades retain device tables, even after a later base change.
    // Old scenario data has no trustworthy origin and is never adopted.
    fun pinnedActor(original: String?, scoped: String, actor: String, driven: Boolean, configured: Boolean): String =
        if (!driven && configured && actor == "me" && (original == null || original == scoped)) actor else scoped

    // A debug build is debuggable; the rehearsal build, the release's code, says it answers the driver (build.gradle.kts).
    fun driven(context: Context): Boolean =
        context.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0 || context.getString(R.string.pronto_driver) == "on"

    @Synchronized
    fun storageActor(context: Context, base: String, actor: String): String {
        val scoped = partition(base, actor)
        val driven = driven(context)
        val prefs = context.getSharedPreferences("pronto-origin", Context.MODE_PRIVATE)
        val original = prefs.getString("original", null)
        val selected = pinnedActor(original, scoped, actor, driven, base == context.getString(R.string.pronto_base).trimEnd('/'))
        if (selected == "me" && original == null) check(prefs.edit().putString("original", scoped).commit())
        return selected
    }

    fun adbPeer(uid: Int) = uid == 2000 || uid == 0

    fun authorized(uid: Int, verifier: String, secret: String?): Boolean =
        adbPeer(uid) && !secret.isNullOrEmpty() &&
            MessageDigest.isEqual(digest(secret).toByteArray(), verifier.toByteArray())
}

// A file the program ships answers at the address it has on the web: the shell's under /shell/, its
// catalogues under /messages/ or /shell/messages/. The asset an address names, or null for any other address.
fun shippedAsset(base: String, url: String): String? {
    if (!url.startsWith("$base/")) return null
    val path = URL(url).path.removePrefix("/")
    return when {
        path.startsWith("shell/") -> path.removePrefix("shell/")
        path.startsWith("messages/") -> path
        else -> null
    }
}

// omnishell's engine contract (start, a UI tree flow, dispatch) with the bridges
// a terminal owes the interpreter: fetch, timers, storage, Intl, the clock's zone.
// One thread runs JS. Every bridge answers by a later evaluate on that thread,
// so a long poll holds nothing but its own socket.
class TerminalEngine(
    private val context: Context,
    private val base: String,
    private val start: String,
    actorName: String,
    private val onReload: () -> Unit,
    private val onExit: () -> Unit,
    // A page of another origin: the host takes it to the system browser.
    private val onOpen: (String) -> Unit,
    // A PDF the page opened: the host shows it in the system's viewer.
    private val onPdf: (ByteArray) -> Unit,
    // Loads an image and answers with its width and height, 0 by 0 when it cannot (Screen.kt).
    private val onImage: (String, (Int, Int) -> Unit) -> Unit,
    // The data key one biometric prompt opened (Unlock.kt), when the app asks for an unlock.
    private val unlocked: SecretKey? = null,
    // The app's own URL scheme, which __native_open may hand on besides https and mailto (OpenPolicy); none by default.
    private val ownScheme: String? = null,
) : AutoCloseable {
    private val actor = LaunchPolicy.storageActor(context, base, actorName)
    private val driven = LaunchPolicy.driven(context)
    private val js = Executors.newSingleThreadExecutor { Thread(null, it, "pronto-quickjs", 16L * 1024 * 1024).apply { isDaemon = true } }
    private val dispatcher = js.asCoroutineDispatcher()
    private val net = Executors.newCachedThreadPool { Thread(it, "pronto-net").apply { isDaemon = true } }
    private val _tree = MutableStateFlow("")
    val tree: StateFlow<String> = _tree
    private val _failure = MutableStateFlow<Throwable?>(null)
    val failure: StateFlow<Throwable?> = _failure
    private val scope = CoroutineScope(SupervisorJob() + dispatcher + CoroutineExceptionHandler { _, e ->
        Log.e("pronto", DeviceLog.failure(driven, "terminal failed", e))
        _failure.value = e
    })
    private val timers = ConcurrentHashMap<Long, Job>()
    private val requests = ConcurrentHashMap<Long, HttpURLConnection>()
    private val answers = ConcurrentHashMap<Long, CompletableDeferred<String>>()
    private val asked = AtomicLong()
    private val random = SecureRandom()
    private lateinit var qjs: QuickJs
    val audio = AudioClips(context.assets) { id, state -> call("__onAudio", "$id", JSONObject.quote(state)) }

    // Always sealed at rest (SealedStore.kt, or the unlock's data key); what an earlier build left in plain preferences moves in once, at
    // the first use, and the marker says so (Kv.kt, Adoption).
    private val store: Kv by lazy {
        val sealed = if (unlocked != null) SealedStore(context, actor, unlocked, Unlock.FILE) else SealedStore(context, actor)
        val marker = Marker(context, actor)
        Adoption.run(marker.exists(), { sealed.plainNamespaces() }, { sealed.migrate(it) }, { marker.write() })
        sealed
    }

    private fun asset(name: String) = context.assets.open(name).bufferedReader().use { it.readText() }

    private fun packaged(url: String): ByteArray? =
        shippedAsset(base, url)?.let { name -> try { context.assets.open(name).use { it.readBytes() } } catch (_: FileNotFoundException) { null } }

    private fun hatches(dir: String): List<String> = (context.assets.list(dir) ?: emptyArray()).flatMap { n ->
        val path = "$dir/$n"
        if (!context.assets.list(path).isNullOrEmpty()) hatches(path) else if (path.endsWith(".js") || path.endsWith(".mjs")) listOf(path) else emptyList()
    }

    private fun call(fn: String, vararg args: String) = scope.launch {
        qjs.evaluate<Any?>("$fn(${args.joinToString(",")}); undefined", "bridge.js", false)
    }

    private fun bridge() {
        qjs.function("__native_log") { a -> DeviceLog.line(driven, a[0] as String, a[1] as String)?.let { Log.i("pronto", it) } }
        qjs.function("__native_emit") { a -> _tree.value = a[0] as String }
        qjs.function("__native_audio") { a ->
            audio.request((a[0] as Number).toLong(), a[1] as String, (a[2] as Number).toLong(), (a[3] as Number).toLong())
            null
        }
        qjs.function("__native_image") { a ->
            val id = (a[0] as Number).toLong()
            onImage(a[1] as String) { width, height -> call("__onImage", "$id", "$width", "$height") }
            null
        }
        qjs.function("__native_base") { _ -> base }
        qjs.function("__native_start") { _ -> start }
        qjs.function("__native_uuid") { _ -> UUID.randomUUID().toString() }
        qjs.function("__native_random") { a -> JSONArray(RandomPolicy.bytes((a[0] as Number).toInt(), random).map { it.toInt() and 0xff }).toString() }
        qjs.function("__native_locale") { _ -> Locale.getDefault().toLanguageTag() }
        qjs.function("__native_zone") { _ -> java.util.TimeZone.getDefault().id }
        qjs.function("__native_reload") { _ -> onReload() }
        qjs.function("__native_exit") { _ -> onExit() }
        qjs.function("__native_open") { a ->
            val url = a[0] as String
            if (OpenPolicy.allows(url, ownScheme)) onOpen(url) else Log.w("pronto", "open refused: an address with the scheme \"${url.substringBefore(':', "").take(20)}\"")
            null
        }
        qjs.function("__native_pdf") { a -> onPdf(Base64.getUrlDecoder().decode(a[0] as String)); null }
        qjs.function("__native_asset") { a -> asset(a[0] as String) }
        qjs.function("__native_timer") { a ->
            val id = (a[0] as Number).toLong()
            val ms = (a[1] as Number).toLong()
            timers[id] = scope.launch {
                delay(ms)
                timers.remove(id)
                qjs.evaluate<Any?>("__onTimer($id); undefined", "timer.js", false)
            }
            null
        }
        qjs.function("__native_clear") { a -> timers.remove((a[0] as Number).toLong())?.cancel(); null }
        qjs.function("__native_kv_get") { a -> store.get(a[0] as String, a[1] as String) }
        qjs.function("__native_kv_set") { a -> store.set(a[0] as String, a[1] as String, a[2] as String); null }
        qjs.function("__native_kv_del") { a -> store.del(a[0] as String, a[1] as String); null }
        qjs.function("__native_kv_clear") { a -> store.clear(a[0] as String); null }
        qjs.function("__native_kv_keys") { a -> JSONArray(store.keys(a[0] as String)).toString() }
        qjs.function("__native_intl") { a -> intl(a[0] as String, a[1] as String, JSONObject(a[2] as String), a[3] as String) }
        qjs.function("__native_fetch") { a ->
            fetch((a[0] as Number).toLong(), a[1] as String, a[2] as String, JSONObject(a[3] as String), a[4] as String?)
            null
        }
        qjs.function("__native_passkeys") { _ -> Passkeys.available }
        qjs.function("__native_passkey") { a ->
            passkey(a[0] as String, a[1] as String, (a[2] as Number).toLong())
            null
        }
//__HEALTH__
//__BRIDGE__
        // The answer of an async question (settled): its promise's value, or why it was rejected.
        qjs.function("__native_answer") { a ->
            val answer = answers.remove((a[0] as Number).toLong())
            if (a[1] as Boolean) answer?.complete(a[2] as String) else answer?.completeExceptionally(IllegalStateException(a[2] as String))
            null
        }
        qjs.function("__native_fetch_abort") { a -> requests.remove((a[0] as Number).toLong())?.let { c -> net.execute { c.disconnect() } }; null }
    }

    // A ceremony of the host's authenticator (Passkeys), answered by a later __onPasskey: the response
    // as WebAuthn's JSON, or the error's name and message.
    private fun passkey(kind: String, options: String, id: Long) {
        net.execute {
            try {
                call("__onPasskey", "$id", "true", JSONObject.quote(Passkeys.run(context, actor, base, kind, options)))
            } catch (e: Exception) {
                Log.w("pronto", DeviceLog.failure(driven, "passkey $kind refused", e))
                val name = (e as? Passkeys.Refused)?.name ?: "NotAllowedError"
                call("__onPasskey", "$id", "false", JSONObject.quote(JSONObject().put("name", name).put("message", e.message ?: name).toString()))
            }
        }
    }

    // The requests the page made and what they answered, for a debug build's driver: a scenario's
    // `response` step reads what an action caused. The newest 300, each with its number.
    private val fetched = ArrayDeque<JSONObject>()
    private var fetchedCount = 0
    private fun note(url: String, method: String, status: Int, body: String) = synchronized(fetched) {
        fetched.addLast(JSONObject().put("n", fetchedCount++).put("url", url).put("method", method).put("status", status).put("body", body.take(2000)))
        if (fetched.size > 300) fetched.removeFirst()
    }
    fun fetches(from: Int): String = synchronized(fetched) {
        JSONObject().put("count", fetchedCount).put("items", JSONArray(fetched.filter { it.getInt("n") >= from })).toString()
    }

    // A body that is not text goes to the page as base64, so none of its bytes is lost.
    private fun answer(id: Long, status: Int, headers: JSONObject, body: ByteArray, text: String? = BodyText.of(body)) =
        call("__onFetch", "$id", "$status", JSONObject.quote(headers.toString()), JSONObject.quote(text ?: Base64.getEncoder().encodeToString(body)), "${text == null}")

    private fun fetch(id: Long, url: String, method: String, headers: JSONObject, body: String?) {
        net.execute {
            try {
                if (method == "GET" && url.startsWith("$base/shell/") && URL(url).path.endsWith(".mp3", true)) {
                    val path = URL(url).path.removePrefix("/shell/")
                    val length = context.assets.openFd(path).use { it.length }
                    val meta = JSONObject().put("content-type", "audio/mpeg").put("content-length", length)
                    call("__onFetch", "$id", "200", JSONObject.quote(meta.toString()), "null", "false")
                    return@execute
                }
                val shipped = if (method == "GET") packaged(url) else null
                if (shipped != null) {
                    val type = when (URL(url).path.substringAfterLast('.')) { "json" -> "application/json"; "pdf" -> "application/pdf"; else -> "text/plain" }
                    answer(id, 200, JSONObject().put("content-type", type), shipped)
                    return@execute
                }
                val c = URL(url).openConnection() as HttpURLConnection
                requests[id] = c
                c.requestMethod = method
                c.connectTimeout = 15_000
                c.readTimeout = 70_000
                c.instanceFollowRedirects = true
                for (k in headers.keys()) c.setRequestProperty(k, headers.getString(k))
                if (body != null) {
                    c.doOutput = true
                    c.outputStream.use { it.write(body.toByteArray()) }
                }
                val status = c.responseCode
                val bytes = (if (status < 400) c.inputStream else c.errorStream)?.use { it.readBytes() } ?: ByteArray(0)
                val text = BodyText.of(bytes)
                val out = JSONObject()
                for ((k, v) in c.headerFields) if (k != null) out.put(k.lowercase(), v.joinToString(", "))
                requests.remove(id)
                note(url, method, status, text ?: "")
                answer(id, status, out, bytes, text)
            } catch (e: Exception) {
                requests.remove(id)
                call("__onFetchFailed", "$id", JSONObject.quote(e.message ?: e.javaClass.name))
            }
        }
    }

    private fun intl(kind: String, tag: String, o: JSONObject, value: String): String {
        val locale = ULocale.forLanguageTag(tag.ifEmpty { Locale.getDefault().toLanguageTag() })
        return when (kind) {
            "canonical" -> locale.toLanguageTag()
            "locale" -> {
                val parsed = try { ULocale.Builder().setLanguageTag(tag).build() }
                    catch (_: android.icu.util.IllformedLocaleException) { return "null" }
                JSONObject().apply {
                    put("tag", parsed.toLanguageTag())
                    put("baseName", ULocale(parsed.baseName).toLanguageTag())
                    put("language", parsed.language.ifEmpty { "und" })
                    if (parsed.script.isNotEmpty()) put("script", parsed.script)
                    if (parsed.country.isNotEmpty()) put("region", parsed.country)
                    put("textInfo", JSONObject().put("direction", if (parsed.isRightToLeft) "rtl" else "ltr"))
                }.toString()
            }
            "maximize" -> ULocale.addLikelySubtags(locale).toLanguageTag()
            "plural" -> PluralRules.forLocale(locale).select(value.toDouble())
            "number" -> NumberFormat.getInstance(locale).apply {
                if (o.has("maximumFractionDigits")) maximumFractionDigits = o.getInt("maximumFractionDigits")
                if (o.has("minimumFractionDigits")) minimumFractionDigits = o.getInt("minimumFractionDigits")
            }.format(value.toDouble())
            "date" -> {
                val f = DateFormat.getInstanceForSkeleton(skeleton(o), locale)
                f.setContext(DisplayContext.CAPITALIZATION_NONE)
                if (o.has("timeZone")) f.timeZone = TimeZone.getTimeZone(o.getString("timeZone"))
                f.format(Date(value.toDouble().toLong()))
            }
            else -> throw IllegalArgumentException("Intl: $kind")
        }
    }

    // Intl's options as ICU's skeleton: the two speak the same CLDR.
    private fun skeleton(o: JSONObject): String = buildString {
        o.optString("year").let { if (it == "numeric") append("y") else if (it == "2-digit") append("yy") }
        o.optString("month").let { append(when (it) { "numeric" -> "M"; "2-digit" -> "MM"; "short" -> "MMM"; "long" -> "MMMM"; "narrow" -> "MMMMM"; else -> "" }) }
        o.optString("day").let { if (it == "numeric") append("d") else if (it == "2-digit") append("dd") }
        o.optString("weekday").let { append(when (it) { "short" -> "E"; "long" -> "EEEE"; "narrow" -> "EEEEE"; else -> "" }) }
        val h24 = o.optString("hourCycle") == "h23" || o.optBoolean("hour12", true).not()
        o.optString("hour").let { if (it.isNotEmpty()) append(if (h24) (if (it == "2-digit") "HH" else "H") else (if (it == "2-digit") "hh" else "h")) }
        o.optString("minute").let { if (it.isNotEmpty()) append("mm") }
        o.optString("second").let { if (it.isNotEmpty()) append("ss") }
        if (isEmpty()) append("yMd")
    }

    fun start(): Job = scope.launch {
        qjs = QuickJs.create(dispatcher)
        qjs.maxStackSize = 12L * 1024 * 1024
        bridge()
        // quickjs-kt converts a script's completion value back to Kotlin and
        // throws on a symbol, so every script here ends in undefined.
        // Parsing terminal.js (about 2 MB) is most of a cold start, so each script's bytecode is kept in
        // the code cache beside the install, stamped by its update time: the next start only evaluates.
        val stamp = context.packageManager.getPackageInfo(context.packageName, 0).lastUpdateTime
        for (name in listOf("prelude.js", "ses.umd.min.js", "terminal.js")) {
            val began = System.currentTimeMillis()
            val kept = File(context.codeCacheDir, "$name.$stamp.qjsc")
            val code = (if (kept.exists()) runCatching { kept.readBytes() }.getOrNull() else null)
                ?: qjs.compile("${asset(name)}\n;undefined", name, false).also { bytes ->
                    context.codeCacheDir.listFiles { f -> f.name.startsWith("$name.") }?.forEach { it.delete() }
                    runCatching { kept.writeBytes(bytes) }
                }
            qjs.evaluate<Any?>(code)
            Log.i("pronto", "evaluated $name in ${System.currentTimeMillis() - began} ms")
        }
        // The host-DOM hatches the shell declares are modules the interpreter imports by their address
        // on the web (shell/hatches/...): bundle.ts made each one module (modules/hatches/...), its own
        // imports inlined, a bound one the hatch contract's driver; so they are named so here. QuickJS
        // evaluates a module as it is added, and a hatch may read the browser (window, navigator) at its
        // top, so they are added once terminal.js has set it up; then the shell boots (main.js __boot).
        for (name in hatches("modules/hatches")) {
            val url = "$base/shell/${name.removePrefix("modules/")}"
            // QuickJS leaves import.meta empty. Hatches resolve sibling assets against their web URL.
            qjs.addModule(url, "import.meta.url = ${JSONObject.quote(url)};\n${asset(name)}")
        }
        qjs.evaluate<Any?>("__boot(); undefined", "boot.js", false)
    }

    fun tap(kind: String, id: String) = call("__onTap", JSONObject.quote(kind), JSONObject.quote(id))
    fun input(id: String, value: String) = call("__onInput", JSONObject.quote(id), JSONObject.quote(value))
    fun back() = call("__goBack")
    // Where the reader is, in dp, and the last of the page's scroll requests the screen met (browser.js).
    fun scrolled(y: Int, met: Int) = call("__onScroll", "$y", "$met")
    // A link the OS handed the app, back from the system browser (or opened from elsewhere).
    fun link(url: String) = call("__onLink", JSONObject.quote(url))
    // The page's viewport in dp: the width, and the height a page that fills the screen reads (display.js).
    fun resize(dp: Int, hdp: Int) = call("__onResize", "$dp", "$hdp")

    // The driver's question over the live DOM, in a debug build.
    suspend fun probe(selector: String): String = script("__probe(${JSONObject.quote(selector)})")
    suspend fun where(): String = script("JSON.stringify(__where())")
    // The number of the card that holds the page as it is now, or null when none does yet (display.js).
    suspend fun card(): Int? = script("__card()").toIntOrNull()
    suspend fun session(): String = script("__session()")
    suspend fun domClick(selector: String): String = script("__domClick(${JSONObject.quote(selector)})")
    // The autofill's questions (FillActivity.kt), each answered once the shell has booted (main.js):
    // the app's handler over the stated rows, a table's rows, and the fill's pins (null, or why refused).
    suspend fun ask(handler: String, reads: List<String>, stated: JSONObject, event: JSONObject): JSONObject =
        JSONObject(settled("__ask(${JSONObject.quote(handler)},${JSONArray(reads)},${JSONObject.quote(stated.toString())},${JSONObject.quote(event.toString())})"))
    suspend fun rows(table: String): List<JSONObject> =
        JSONArray(settled("__rows(${JSONObject.quote(table)})")).let { a -> List(a.length(), a::getJSONObject) }
    suspend fun commit(table: String, patches: JSONArray): String? =
        settled("__patch(${JSONObject.quote(table)},${JSONObject.quote(patches.toString())})").ifEmpty { null }
    // An async question (main.js's __ask, __rows, __patch): evaluate hands back the promise itself, not what it
    // settles to, so the page's answer comes through __native_answer once the promise has settled.
    private suspend fun settled(expression: String): String {
        val id = asked.incrementAndGet()
        val answer = CompletableDeferred<String>()
        answers[id] = answer
        withContext(dispatcher) {
            qjs.evaluate<Any?>("Promise.resolve($expression).then((v) => __native_answer($id, true, String(v)), (e) => __native_answer($id, false, String(e?.message ?? e))); undefined", "answer.js", false)
        }
        return answer.await()
    }
    private suspend fun script(expression: String): String = withContext(dispatcher) {
        qjs.evaluate<String>(expression, "probe.js", false)
    }

    override fun close() {
        scope.cancel()
        audio.foreground(false)
        requests.values.forEach { c -> net.execute { c.disconnect() } }
        js.submit { if (::qjs.isInitialized) qjs.close() }.get()
        js.shutdown()
        net.shutdown()
    }
}

/** Where `__native_open` may hand an address (native/bridges.cue `open`): https, mailto and the app's own scheme, compared lowercased; any other scheme, or none at the very start, is refused. */
object OpenPolicy {
    private val scheme = Regex("^([A-Za-z][A-Za-z0-9+.-]*):")
    private val passed = setOf("https", "mailto")

    fun allows(url: String, own: String?): Boolean {
        val s = scheme.find(url)?.groupValues?.get(1)?.lowercase() ?: return false
        return s in passed || (!own.isNullOrEmpty() && s == own.lowercase())
    }
}

/**
 * What the device's log holds. A debug or rehearsal build's (`driven`) has the page's console and each exception whole. A release's has
 * neither's text: that an error was logged, and an exception's class and place.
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

/** A response's body as text, or null when its bytes are not UTF-8: a PDF, a picture. */
object BodyText {
    fun of(body: ByteArray): String? =
        try { Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(body)).toString() } catch (_: CharacterCodingException) { null }
}

/** How many bytes `__native_random` gives (native/bridges.cue `random`): the count the page asks for, held between none and the most, so a page cannot ask for memory the app lacks. */
object RandomPolicy {
    const val MOST = 65536

    fun bytes(count: Int, random: java.util.Random): ByteArray = ByteArray(count.coerceIn(0, MOST)).also(random::nextBytes)
}
