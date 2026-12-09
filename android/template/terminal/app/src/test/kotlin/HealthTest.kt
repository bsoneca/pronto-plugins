package __APPLICATION_ID__

import androidx.health.connect.client.records.DistanceRecord
import androidx.health.connect.client.records.ExerciseSessionRecord
import androidx.health.connect.client.records.HeartRateRecord
import androidx.health.connect.client.records.HeartRateVariabilityRmssdRecord
import androidx.health.connect.client.records.Record
import androidx.health.connect.client.records.RestingHeartRateRecord
import androidx.health.connect.client.records.SleepSessionRecord
import androidx.health.connect.client.records.metadata.Metadata
import androidx.health.connect.client.units.Length
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test
import java.time.Instant
import java.time.ZoneOffset

// The Health Connect bridge's pure half (HealthJson.kt) over the cases in android_cases.json (android/cases.cue).
class HealthTest {
    private val health get() = Cases.all.getJSONObject("health")

    private fun time(o: JSONObject, k: String) = Instant.parse(o.getString(k))
    private fun zone(o: JSONObject, k: String) = Cases.str(o, k)?.let(ZoneOffset::of)

    // A record from the very JSON it must give back.
    private fun made(o: JSONObject): Pair<Record, HealthJson.Meta> {
        val m = o.getJSONObject("metadata")
        val meta = HealthJson.Meta(m.getString("id"), time(m, "lastModifiedTime"), m.getString("dataOrigin"))
        val empty = Metadata.manualEntry()
        val record: Record = when (o.getString("recordType")) {
            "SleepSessionRecord" -> SleepSessionRecord(
                time(o, "startTime"), zone(o, "startZoneOffset"), time(o, "endTime"), zone(o, "endZoneOffset"), empty,
                Cases.str(o, "title"), Cases.str(o, "notes"),
                Cases.list(o.getJSONArray("stages")).map { SleepSessionRecord.Stage(time(it, "startTime"), time(it, "endTime"), it.getInt("stage")) },
            )
            "ExerciseSessionRecord" -> ExerciseSessionRecord(
                time(o, "startTime"), zone(o, "startZoneOffset"), time(o, "endTime"), zone(o, "endZoneOffset"), empty,
                o.getInt("exerciseType"), Cases.str(o, "title"), Cases.str(o, "notes"),
            )
            "HeartRateRecord" -> HeartRateRecord(
                time(o, "startTime"), zone(o, "startZoneOffset"), time(o, "endTime"), zone(o, "endZoneOffset"),
                Cases.list(o.getJSONArray("samples")).map { HeartRateRecord.Sample(time(it, "time"), it.getLong("beatsPerMinute")) }, empty,
            )
            "DistanceRecord" -> DistanceRecord(
                time(o, "startTime"), zone(o, "startZoneOffset"), time(o, "endTime"), zone(o, "endZoneOffset"),
                Length.meters(o.getJSONObject("distance").getDouble("inMeters")), empty,
            )
            "RestingHeartRateRecord" -> RestingHeartRateRecord(time(o, "time"), zone(o, "zoneOffset"), o.getLong("beatsPerMinute"), empty)
            "HeartRateVariabilityRmssdRecord" -> HeartRateVariabilityRmssdRecord(time(o, "time"), zone(o, "zoneOffset"), o.getDouble("heartRateVariabilityMillis"), empty)
            else -> error("no record ${o.getString("recordType")}")
        }
        return record to meta
    }

    // org.json has no equality of its own: numbers by value, objects by their keys.
    private fun plain(v: Any?): Any? = when (v) {
        is JSONObject -> v.keys().asSequence().associateWith { plain(v.get(it)) }
        is JSONArray -> List(v.length()) { plain(v.get(it)) }
        is Number -> v.toDouble()
        JSONObject.NULL -> null
        else -> v
    }

    @Test
    fun recordsAsJson() {
        for (c in Cases.list(health.getJSONArray("records"))) {
            val (record, meta) = made(c.getJSONObject("record"))
            assertEquals(c.getString("why"), plain(c.getJSONObject("record")), plain(HealthJson.record(record, meta)))
        }
    }

    @Test
    fun pagesOfTheAllowedOrigins() {
        for (c in Cases.list(health.getJSONArray("pages"))) {
            val records = Cases.list(c.getJSONArray("records")).map(::made)
            val page = HealthJson.page(records, Cases.str(c, "next"), Cases.strings(c.getJSONArray("origins")).toSet())
            val ids = Cases.list(page.getJSONArray("records")).map { it.getJSONObject("metadata").getString("id") }
            assertEquals(c.getString("why"), Cases.strings(c.getJSONArray("ids")), ids)
            assertEquals(c.getString("why"), Cases.str(c, "pageToken"), Cases.str(page, "pageToken"))
        }
    }

    @Test
    fun theOrigins() {
        for (c in Cases.list(health.getJSONArray("origins"))) {
            val got = HealthJson.origins(Cases.strings(c.getJSONArray("declared")), Cases.str(c, "extra"), c.getBoolean("driven"))
            assertEquals(c.getString("why"), Cases.strings(c.getJSONArray("want")).toSet(), got)
        }
    }

    @Test
    fun changesTokens() {
        for (c in Cases.list(health.getJSONArray("tokens"))) {
            val types = Cases.strings(c.getJSONArray("types"))
            assertEquals(c.getString("why"), types to c.getString("raw"), HealthJson.untoken(HealthJson.token(types, c.getString("raw"))))
        }
    }
}
