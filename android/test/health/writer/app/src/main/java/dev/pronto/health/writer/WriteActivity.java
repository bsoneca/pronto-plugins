package dev.pronto.health.writer;

import android.app.Activity;
import android.health.connect.HealthConnectException;
import android.health.connect.HealthConnectManager;
import android.health.connect.InsertRecordsResponse;
import android.health.connect.datatypes.DistanceRecord;
import android.health.connect.datatypes.ExerciseSessionRecord;
import android.health.connect.datatypes.ExerciseSessionType;
import android.health.connect.datatypes.HeartRateRecord;
import android.health.connect.datatypes.HeartRateVariabilityRmssdRecord;
import android.health.connect.datatypes.Metadata;
import android.health.connect.datatypes.Record;
import android.health.connect.datatypes.RestingHeartRateRecord;
import android.health.connect.datatypes.SleepSessionRecord;
import android.health.connect.datatypes.units.Length;
import android.os.Bundle;
import android.os.OutcomeReceiver;
import android.util.Log;
import java.time.Instant;
import java.time.temporal.ChronoUnit;
import java.util.List;

/** One made-up record of each type, an hour or so ago, inserted each time it is started. */
public class WriteActivity extends Activity {
    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        Instant end = Instant.now().minus(1, ChronoUnit.HOURS);
        Instant start = end.minus(1, ChronoUnit.HOURS);
        Metadata meta = new Metadata.Builder().build();
        List<Record> records = List.of(
            new SleepSessionRecord.Builder(meta, start, end)
                .setStages(List.of(new SleepSessionRecord.Stage(start, end, SleepSessionRecord.StageType.STAGE_TYPE_SLEEPING_LIGHT)))
                .build(),
            new RestingHeartRateRecord.Builder(meta, end, BuildConfig.RESTING_BPM).build(),
            new HeartRateVariabilityRmssdRecord.Builder(meta, end, 40.0).build(),
            new ExerciseSessionRecord.Builder(meta, start, end, ExerciseSessionType.EXERCISE_SESSION_TYPE_RUNNING).build(),
            new HeartRateRecord.Builder(meta, start, end, List.of(new HeartRateRecord.HeartRateSample(120, start.plusSeconds(60)))).build(),
            new DistanceRecord.Builder(meta, start, end, Length.fromMeters(1000)).build());
        getSystemService(HealthConnectManager.class).insertRecords(records, getMainExecutor(),
            new OutcomeReceiver<InsertRecordsResponse, HealthConnectException>() {
                @Override
                public void onResult(InsertRecordsResponse response) {
                    Log.i("healthwriter", "inserted " + response.getRecords().size());
                    finish();
                }

                @Override
                public void onError(HealthConnectException error) {
                    Log.e("healthwriter", "refused " + error.getErrorCode());
                    finish();
                }
            });
    }
}
