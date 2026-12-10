package __APPLICATION_ID__

import androidx.health.connect.client.records.DistanceRecord
import androidx.health.connect.client.records.ExerciseSessionRecord
import androidx.health.connect.client.records.HeartRateRecord
import androidx.health.connect.client.records.HeartRateVariabilityRmssdRecord
import androidx.health.connect.client.records.Record
import androidx.health.connect.client.records.RestingHeartRateRecord
import androidx.health.connect.client.records.SleepSessionRecord
import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneOffset
import kotlin.reflect.KClass

// The pure half of the Health Connect bridge (Health.kt): a record as plain JSON in Health Connect's own field
// names, nothing mapped, and which packages' records are given. Instants are ISO 8601 text, zone offsets "Z" or
// "+HH:MM", enums Health Connect's integers.
object HealthJson {
    /** The record types a name of android.json's `health.read` stands for. */
    val types: Map<String, KClass<out Record>> = mapOf(
        "SleepSession" to SleepSessionRecord::class,
        "RestingHeartRate" to RestingHeartRateRecord::class,
        "HeartRateVariabilityRmssd" to HeartRateVariabilityRmssdRecord::class,
        "ExerciseSession" to ExerciseSessionRecord::class,
        "HeartRate" to HeartRateRecord::class,
        "Distance" to DistanceRecord::class,
    )

    /** What every record says of itself, apart from its class (a record's own Metadata cannot be made in a test). */
    data class Meta(val id: String, val lastModifiedTime: Instant, val dataOrigin: String)

    fun meta(r: Record) = Meta(r.metadata.id, r.metadata.lastModifiedTime, r.metadata.dataOrigin.packageName)

    /** The packages whose records are given: the declared ones, or, in a build that answers the driver, the starter's. */
    fun origins(declared: List<String>, extra: String?, driven: Boolean): Set<String> {
        val over = if (driven) extra.orEmpty().split(',').filter { it.isNotBlank() } else emptyList()
        return over.ifEmpty { declared }.toSet()
    }

    fun record(r: Record, m: Meta = meta(r)): JSONObject {
        val o = JSONObject()
            .put("recordType", r.javaClass.simpleName)
            .put("metadata", JSONObject().put("id", m.id).put("lastModifiedTime", m.lastModifiedTime.toString()).put("dataOrigin", m.dataOrigin))
        fun span(start: Instant, startOffset: ZoneOffset?, end: Instant, endOffset: ZoneOffset?) {
            o.put("startTime", start.toString()).put("startZoneOffset", offset(startOffset))
            o.put("endTime", end.toString()).put("endZoneOffset", offset(endOffset))
        }
        fun at(time: Instant, zone: ZoneOffset?) {
            o.put("time", time.toString()).put("zoneOffset", offset(zone))
        }
        when (r) {
            is SleepSessionRecord -> {
                span(r.startTime, r.startZoneOffset, r.endTime, r.endZoneOffset)
                o.put("title", r.title ?: JSONObject.NULL).put("notes", r.notes ?: JSONObject.NULL)
                o.put("stages", JSONArray(r.stages.map { JSONObject().put("startTime", it.startTime.toString()).put("endTime", it.endTime.toString()).put("stage", it.stage) }))
            }
            is ExerciseSessionRecord -> {
                span(r.startTime, r.startZoneOffset, r.endTime, r.endZoneOffset)
                o.put("exerciseType", r.exerciseType).put("title", r.title ?: JSONObject.NULL).put("notes", r.notes ?: JSONObject.NULL)
            }
            is HeartRateRecord -> {
                span(r.startTime, r.startZoneOffset, r.endTime, r.endZoneOffset)
                o.put("samples", JSONArray(r.samples.map { JSONObject().put("time", it.time.toString()).put("beatsPerMinute", it.beatsPerMinute) }))
            }
            is DistanceRecord -> {
                span(r.startTime, r.startZoneOffset, r.endTime, r.endZoneOffset)
                o.put("distance", JSONObject().put("inMeters", r.distance.inMeters))
            }
            is RestingHeartRateRecord -> {
                at(r.time, r.zoneOffset)
                o.put("beatsPerMinute", r.beatsPerMinute)
            }
            is HeartRateVariabilityRmssdRecord -> {
                at(r.time, r.zoneOffset)
                o.put("heartRateVariabilityMillis", r.heartRateVariabilityMillis)
            }
            else -> throw IllegalArgumentException("no JSON for ${r.javaClass.simpleName}")
        }
        return o
    }

    private fun offset(z: ZoneOffset?): Any = z?.toString() ?: JSONObject.NULL

    /** The records of the allowed packages, in the order given. */
    fun allowed(records: List<Pair<Record, Meta>>, origins: Set<String>): JSONArray =
        JSONArray(records.filter { it.second.dataOrigin in origins }.map { record(it.first, it.second) })

    /** One page of a read. `pageToken` is null on the last; a page may hold no record and still have a next. */
    fun page(records: List<Pair<Record, Meta>>, next: String?, origins: Set<String>): JSONObject =
        JSONObject().put("records", allowed(records, origins)).put("pageToken", next?.ifEmpty { null } ?: JSONObject.NULL)

    /** A changes token says its types, so their grants are checked again when it is used. */
    fun token(types: List<String>, raw: String) = "${types.joinToString(",")}|$raw"

    fun untoken(token: String): Pair<List<String>, String> {
        require('|' in token) { "not a changes token of this app" }
        return token.substringBefore('|').split(',') to token.substringAfter('|')
    }
}
