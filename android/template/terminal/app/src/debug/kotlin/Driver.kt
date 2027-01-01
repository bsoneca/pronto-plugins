package __APPLICATION_ID__

import android.content.Context
import android.net.LocalServerSocket
import android.net.LocalSocket
import android.net.LocalSocketAddress
import android.view.View
import android.view.inputmethod.InputMethodManager
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import kotlin.concurrent.thread

class ScenarioActivity : MainActivity() {
    override val scenario = true
}

// integrate@android's eyes: a per-run socket in debug and rehearsal, reached through adb
// forward. A line in, a line out: {"probe": selector} answers the DOM's elements;
// {"bounds": id} the drawn view's rectangle on screen, so a tap is the system's own;
// {"where": true} the page's address; {"session": true} the token, id and guest-ness of the session it holds;
// {"click": selector} a script's click on the DOM's element, whatever the screen shows;
// {"fetches": n} the requests the page made from number n on, and what they answered;
// {"display": true} whether the page has the whole screen (`fullscreen`, the bars hidden, or `standard`), its viewport in dp and the screen in px;
// {"frames": true} how many times the screen was drawn; {"settled": true} whether it shows the page as it is now;
// {"hideKeyboard": true} puts the keyboard away, as a person would, without a key the app reads.
object Driver {
    @Volatile private var server: LocalServerSocket? = null
    private lateinit var address: LocalSocketAddress
    private lateinit var listener: Thread

    fun attach(activity: MainActivity, engine: TerminalEngine, root: View) {
        detach()
        val verifier = activity.intent.getStringExtra("driver") ?: return
        if (!verifier.matches(Regex("[0-9a-f]{64}"))) return
        address = LocalSocketAddress("pronto-$verifier")
        val socket = LocalServerSocket(address.name)
        server = socket
        listener = thread(isDaemon = true, name = "pronto-driver") {
            while (server === socket) {
                val c = runCatching { socket.accept() }.getOrNull() ?: break
                if (server !== socket) { c.close(); break }
                val uid = c.peerCredentials.uid
                if (!LaunchPolicy.adbPeer(uid)) { c.close(); continue }
                thread(isDaemon = true) {
                    c.use {
                        val q = try {
                            it.soTimeout = 5000
                            val line = it.inputStream.bufferedReader().readLine() ?: return@use
                            JSONObject(line)
                        } catch (_: java.io.IOException) { return@use }
                        catch (_: org.json.JSONException) { return@use }
                        if (!LaunchPolicy.authorized(uid, verifier, q.opt("secret") as? String)) return@use
                        if (server !== socket) return@use
                        val answer = when {
                            q.has("probe") -> runBlocking { engine.probe(q.getString("probe")) }
                            q.has("bounds") -> bounds(activity, root, q.getString("bounds"))
                            q.has("hideKeyboard") -> hideKeyboard(activity, root)
                            q.has("where") -> runBlocking { engine.where() }
                            q.has("session") -> runBlocking { engine.session() }
                            q.has("click") -> runBlocking { engine.domClick(q.getString("click")) }
                            q.has("fetches") -> engine.fetches(q.getInt("fetches"))
                            q.has("frames") -> activity.frames.toString()
                            q.has("settled") -> runBlocking { activity.settled() }.toString()
                            q.has("display") -> display(activity, root)
                            // The pages the app left for since last asked (a stand-in browser's start).
                            q.has("trips") -> org.json.JSONArray(activity.takeTrips()).toString()
                            else -> "null"
                        }
                        it.getOutputStream().write((answer + "\n").toByteArray())
                    }
                }
            }
        }
    }

    private fun bounds(activity: MainActivity, root: View, id: String): String {
        var out = "null"
        val done = java.util.concurrent.CountDownLatch(1)
        activity.runOnUiThread {
            root.findViewWithTag<View>(id)?.takeIf { it.isShown }?.let { v ->
                val at = IntArray(2)
                v.getLocationOnScreen(at)
                out = JSONObject().put("x", at[0]).put("y", at[1]).put("w", v.width).put("h", v.height).toString()
            }
            done.countDown()
        }
        done.await()
        return out
    }

    private fun display(activity: MainActivity, root: View): String {
        var out = "null"
        val done = java.util.concurrent.CountDownLatch(1)
        activity.runOnUiThread {
            val (mode, viewport) = activity.displayed().split(" ")
            val (w, h) = viewport.split("x").map { it.toInt() }
            val screen = root.rootView
            out = JSONObject().put("mode", mode).put("viewport", JSONObject().put("w", w).put("h", h))
                .put("screen", JSONObject().put("w", screen.width).put("h", screen.height)).toString()
            done.countDown()
        }
        done.await()
        return out
    }

    private fun hideKeyboard(activity: MainActivity, root: View): String {
        val done = java.util.concurrent.CountDownLatch(1)
        activity.runOnUiThread {
            val ime = activity.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
            ime.hideSoftInputFromWindow(root.windowToken, 0)
            activity.currentFocus?.clearFocus()
            done.countDown()
        }
        done.await()
        return "true"
    }

    fun detach() {
        val socket = server ?: return
        server = null
        // close alone leaves accept blocked with the abstract name still bound.
        // Wake only the accept thread, never wait for a request that needs the UI.
        socket.use {
            LocalSocket().use { it.connect(address) }
            listener.join()
        }
    }
}
