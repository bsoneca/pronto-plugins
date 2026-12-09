package scenarios

// The terminal reads Health Connect on an emulator (android/test/health/run.sh). The records are made up and
// inserted by android/test/health/writer. The app declares an origin nobody has; the run names the writer's
// package in the start extra (PRONTO_ANDROID_HEALTH_ORIGINS), as only a debug or rehearsal build takes it.
let read = "SleepSession 1; RestingHeartRate 1; HeartRateVariabilityRmssd 1; ExerciseSession 1; HeartRate 1; Distance 1; from dev.pronto.health.writer; resting 52"

scenarios: {
	"a read before any grant is refused, never empty": {
		steps: [
			{open: "/"},
			{text: {of: "#status", is: "available"}},
			{click: "#read"},
			{text: {of: "#answer", is: "HealthDenied"}},
		]
	}

	"the system's dialog refused is a denial": {
		steps: [
			{open: "/"},
			{click: "#allow"},
			{native: {text: "Don't allow", tap: true}, why: "Health Connect's own dialog"},
			{text: {of: "#answer", is: "HealthDenied"}},
		]
	}

	"granted, it reads the declared origin alone and hears of new records": {
		steps: [
			{open: "/"},
			{click: "#allow"},
			{native: {text: "Allow all", tap: true}, why: "Health Connect's own dialog"},
			{native: {text: "Allow", tap: true}},
			{native: {text: "Allow Health to access past data?"}, why: "a second dialog asks for history older than 30 days", timeout: 20},
			{native: {text: "Allow", tap: true}},
			{text: {of: "#answer", matches: "^allowed 6 "}, timeout: 20},
			{click: "#read"},
			{text: {of: "#answer", is: read}, why: "the other writer's records are not given"},
			{click: "#token"},
			{text: {of: "#answer", is: "token taken"}},
			{launch: "dev.pronto.health.writer/.WriteActivity"},
			{pause: 3, why: "the writer inserts and finishes"},
			{open: "/"},
			{click: "#changes"},
			{text: {of: "#answer", is: "upserts 6 from dev.pronto.health.writer"}},
			{log: "PRONTO HEALTH read RestingHeartRate: 1 records"},
		]
	}
}
