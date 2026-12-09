package __APPLICATION_ID__

import android.app.Activity
import android.content.Context
import android.content.pm.ApplicationInfo
import android.os.Bundle
import android.util.Log
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.HealthConnectFeatures
import androidx.health.connect.client.PermissionController
import androidx.health.connect.client.changes.DeletionChange
import androidx.health.connect.client.changes.UpsertionChange
import androidx.health.connect.client.permission.HealthPermission
import androidx.health.connect.client.records.Record
import androidx.health.connect.client.records.metadata.DataOrigin
import androidx.health.connect.client.request.ChangesTokenRequest
import androidx.health.connect.client.request.ReadRecordsRequest
import androidx.health.connect.client.time.TimeRangeFilter
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant
import java.util.concurrent.atomic.AtomicLong
import kotlin.reflect.KClass

// The __native_health bridge (android.json's `health`): Health Connect's answers as JSON (HealthJson.kt).
// Only the declared record types are asked for or read, only from the declared packages. A refusal is a
// named error, never an empty answer. The log holds types and counts, never a record's value.
object Health {
    private val declared = listOf<String>(__HEALTH_READ__)
    private val packages = listOf<String>(__HEALTH_ORIGINS__)
    private val asked = AtomicLong()

    private class Refused(val kind: String, message: String) : Exception(message)

    fun ask(context: Context, scope: CoroutineScope, op: String, args: String, answer: (Boolean, String) -> Unit) {
        scope.launch(Dispatchers.Default) {
            try {
                answer(true, run(context, op, JSONObject(args)).toString())
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                val name = when (e) {
                    is Refused -> e.kind
                    is SecurityException -> "HealthDenied"
                    else -> "HealthError"
                }
                // The platform's message may quote what it was given, so only an own refusal's is passed on.
                val message = if (e is Refused) e.message else "$op failed: ${e.javaClass.simpleName}"
                Log.w("pronto", "PRONTO HEALTH $op refused: $name (${e.javaClass.simpleName})")
                answer(false, JSONObject().put("name", name).put("message", message).toString())
            }
        }
    }

    private fun origins(context: Context): Set<DataOrigin> {
        // As MainActivity gates its base: a debug or rehearsal build takes its starter's, a release never.
        val driven = context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0 || context.getString(R.string.pronto_driver) == "on"
        val extra = (context as? Activity)?.intent?.getStringExtra("health_origins")
        return HealthJson.origins(packages, extra, driven).map(::DataOrigin).toSet()
    }

    private fun status(context: Context) = when (HealthConnectClient.getSdkStatus(context)) {
        HealthConnectClient.SDK_AVAILABLE -> "available"
        HealthConnectClient.SDK_UNAVAILABLE_PROVIDER_UPDATE_REQUIRED -> "update_required"
        else -> "unavailable"
    }

    private fun client(context: Context): HealthConnectClient {
        val status = status(context)
        if (status == "update_required") throw Refused("HealthUpdateRequired", "Health Connect needs an update")
        if (status != "available") throw Refused("HealthUnavailable", "this device has no Health Connect")
        return HealthConnectClient.getOrCreate(context)
    }

    private fun classOf(type: String): KClass<out Record> {
        if (type !in declared) throw Refused("HealthUndeclared", "$type is not in android.json's health.read")
        return HealthJson.types.getValue(type)
    }

    private fun permission(type: String) = HealthPermission.getReadPermission(classOf(type))

    private fun strings(a: JSONArray) = List(a.length(), a::getString).also {
        if (it.isEmpty()) throw Refused("HealthError", "name at least one record type")
    }

    private suspend fun allowed(client: HealthConnectClient, types: List<String>) {
        val needed = types.associateWith(::permission)
        val granted = client.permissionController.getGrantedPermissions()
        val denied = needed.filterValues { it !in granted }.keys
        if (denied.isNotEmpty()) throw Refused("HealthDenied", "not allowed to read ${denied.joinToString()}")
    }

    private fun granted(held: Set<String>) = JSONObject()
        .put("granted", JSONArray(declared.filter { permission(it) in held }))
        .put("history", HealthPermission.PERMISSION_READ_HEALTH_DATA_HISTORY in held)

    private suspend fun run(context: Context, op: String, args: JSONObject): JSONObject = when (op) {
        "status" -> {
            val status = status(context)
            val held = if (status == "available") client(context).permissionController.getGrantedPermissions() else emptySet()
            granted(held).put("status", status)
        }
        "request" -> request(context, strings(args.getJSONArray("types")))
        "read" -> read(context, args)
        "changesToken" -> {
            val types = strings(args.getJSONArray("types"))
            val client = client(context)
            allowed(client, types)
            val raw = client.getChangesToken(ChangesTokenRequest(types.map(::classOf).toSet(), origins(context)))
            JSONObject().put("token", HealthJson.token(types, raw))
        }
        "changes" -> changes(context, args.getString("token"))
        else -> throw Refused("HealthError", "no such question: $op")
    }

    // The system's own dialog, for the types and, where the device has it, for history older than 30 days.
    private suspend fun request(context: Context, types: List<String>): JSONObject {
        val client = client(context)
        val wanted = types.map(::permission).toMutableSet()
        if (client.features.getFeatureStatus(HealthConnectFeatures.FEATURE_READ_HEALTH_DATA_HISTORY) == HealthConnectFeatures.FEATURE_STATUS_AVAILABLE) {
            wanted.add(HealthPermission.PERMISSION_READ_HEALTH_DATA_HISTORY)
        }
        if (!client.permissionController.getGrantedPermissions().containsAll(wanted)) {
            val activity = context as? ComponentActivity ?: throw Refused("HealthError", "permissions are asked from a screen")
            val answered = CompletableDeferred<Unit>()
            withContext(Dispatchers.Main) {
                val launcher = activity.activityResultRegistry.register("pronto-health-${asked.incrementAndGet()}", PermissionController.createRequestPermissionResultContract()) { answered.complete(Unit) }
                try {
                    launcher.launch(wanted)
                    answered.await()
                } finally {
                    launcher.unregister()
                }
            }
        }
        val held = client.permissionController.getGrantedPermissions()
        if (types.none { permission(it) in held }) throw Refused("HealthDenied", "not allowed to read ${types.joinToString()}")
        Log.i("pronto", "PRONTO HEALTH request: ${types.count { permission(it) in held }} of ${types.size} types allowed")
        return granted(held)
    }

    private suspend fun read(context: Context, args: JSONObject): JSONObject {
        val type = args.getString("type")
        val client = client(context)
        allowed(client, listOf(type))
        val from = origins(context)
        val response = client.readRecords(
            ReadRecordsRequest(
                recordType = classOf(type),
                timeRangeFilter = TimeRangeFilter.between(Instant.parse(args.getString("start")), Instant.parse(args.getString("end"))),
                dataOriginFilter = from,
                pageToken = if (args.isNull("pageToken")) null else args.getString("pageToken"),
            ),
        )
        val page = HealthJson.page(response.records.map { it to HealthJson.meta(it) }, response.pageToken, from.map { it.packageName }.toSet())
        Log.i("pronto", "PRONTO HEALTH read $type: ${page.getJSONArray("records").length()} records")
        return page
    }

    private suspend fun changes(context: Context, token: String): JSONObject {
        val (types, raw) = HealthJson.untoken(token)
        val client = client(context)
        allowed(client, types)
        val response = client.getChanges(raw)
        if (response.changesTokenExpired) throw Refused("HealthTokenExpired", "the changes token expired: read again and take a new one")
        val from = origins(context).map { it.packageName }.toSet()
        val changes = JSONArray()
        for (change in response.changes) {
            if (change is DeletionChange) changes.put(JSONObject().put("deleted", change.recordId))
            if (change is UpsertionChange && change.record.metadata.dataOrigin.packageName in from) {
                changes.put(JSONObject().put("upsert", HealthJson.record(change.record)))
            }
        }
        Log.i("pronto", "PRONTO HEALTH changes ${types.joinToString()}: ${changes.length()} changes")
        return JSONObject().put("changes", changes).put("token", HealthJson.token(types, response.nextChangesToken)).put("more", response.hasMore)
    }
}

// Why the app reads health data: what Android shows from its permission dialog and settings.
class HealthRationaleActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val label = applicationInfo.loadLabel(packageManager)
        setContentView(TextView(this).apply {
            text = "$label reads the health data you allow from Health Connect, to use it in the app. You can withdraw the permission in Health Connect at any time."
            setPadding(48, 96, 48, 48)
        })
    }
}
