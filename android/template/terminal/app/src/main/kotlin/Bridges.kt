package __APPLICATION_ID__

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong

// What an app writes in android/bridges/ for a step only native code can do, as a camera library of a vendor's.
// It runs on the main thread, once the declared permissions are held, a new object for each opening. It takes the
// page's message, may `say` others on the way, and returns its answer. It is cancelled when the page closes it or
// the screen goes, so it takes down what it put up in a `finally` or in `invokeOnCancellation`.
fun interface Bridge {
    suspend fun open(activity: ComponentActivity, message: JSONObject, say: (JSONObject) -> Unit): JSONObject
}

// The __native_bridge bridge (android.json's `bridges`): only a declared name opens, with JSON in and out. The log
// holds names, never a message, which may carry a session's token.
class Bridges(private val context: Context, private val scope: CoroutineScope, private val answer: (Long, String, JSONObject) -> Unit) {
    private class Declared(val permissions: List<String>, val make: () -> Bridge)

    private class Refused(val kind: String, message: String, val permanent: Boolean = false) : Exception(message)

    private val declared = mapOf<String, Declared>(
//__BRIDGES__
    )
    private val opened = ConcurrentHashMap<Long, Job>()

    fun ask(op: String, args: JSONObject, id: Long) {
        when (op) {
            "open" -> open(args.getString("name"), args.getJSONObject("message"), id)
            "close" -> opened.remove(id)?.cancel()
            "settings" -> context.startActivity(
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        }
    }

    private fun open(name: String, message: JSONObject, id: Long) {
        // Kept before it starts, so a close that follows at once finds it.
        val job = scope.launch(Dispatchers.Main, CoroutineStart.LAZY) {
            try {
                val bridge = declared[name] ?: throw Refused("BridgeUndeclared", "$name is not in android.json's bridges")
                val activity = context as? ComponentActivity ?: throw Refused("BridgeError", "a bridge opens from a screen")
                allow(activity, bridge.permissions)
                DeviceLog.info("PRONTO BRIDGE $name opened")
                val result = bridge.make().open(activity, message) { answer(id, "message", it) }
                DeviceLog.info("PRONTO BRIDGE $name answered")
                answer(id, "answer", result)
            } catch (e: Throwable) {
                // Closed by the page, or its screen gone: nobody waits for an answer. A time limit of the bridge's
                // own (withTimeout) is a cancellation too, and is a failure the page hears.
                ensureActive()
                val refused = e as? Refused
                DeviceLog.warn("PRONTO BRIDGE${DeviceLog.name(name in declared || LaunchPolicy.driven(context), name)} refused: ${refused?.kind ?: "BridgeError (${e.javaClass.simpleName} at ${e.stackTrace.firstOrNull()})"}")
                answer(id, "error", JSONObject()
                    .put("name", refused?.kind ?: "BridgeError")
                    // A library's message may quote what it was given, so only an own refusal's is passed on.
                    .put("message", refused?.message ?: "$name failed: ${e.javaClass.simpleName}")
                    .put("permanent", refused?.permanent ?: false))
            } finally {
                opened.remove(id)
            }
        }
        opened[id] = job
        job.start()
    }

    private suspend fun allow(activity: ComponentActivity, permissions: List<String>) {
        fun missing() = permissions.filter { ContextCompat.checkSelfPermission(activity, it) != PackageManager.PERMISSION_GRANTED }
        val wanted = missing()
        if (wanted.isEmpty()) return
        val answered = CompletableDeferred<Unit>()
        val launcher = activity.activityResultRegistry.register("pronto-bridge-${asked.incrementAndGet()}", ActivityResultContracts.RequestMultiplePermissions()) { answered.complete(Unit) }
        try {
            launcher.launch(wanted.toTypedArray())
            answered.await()
        } finally {
            launcher.unregister()
        }
        val denied = missing()
        if (denied.isEmpty()) return
        // Refused for good, Android shows its dialog no more and only the system's settings can allow it. It says the
        // same of a permission never refused, as after a dialog put away without an answer, so a refusal is kept.
        val refusals = activity.getSharedPreferences("pronto-bridges", Context.MODE_PRIVATE)
        val (again, silent) = denied.partition { ActivityCompat.shouldShowRequestPermissionRationale(activity, it) }
        refusals.edit().apply { again.forEach { putBoolean(it, true) } }.apply()
        val permanent = silent.any { refusals.getBoolean(it, false) }
        throw Refused("BridgeDenied", "not allowed: ${denied.joinToString()}", permanent)
    }

    private companion object {
        val asked = AtomicLong()
    }
}
