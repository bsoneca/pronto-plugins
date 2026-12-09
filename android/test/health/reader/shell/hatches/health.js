// Asks the phone's Health Connect bridge (navigator.health) and writes what it answered, for the scenarios.
const TYPES = ["SleepSession", "RestingHeartRate", "HeartRateVariabilityRmssd", "ExerciseSession", "HeartRate", "Distance"];

export default function mount(screen) {
  const health = navigator.health;
  const answer = screen.querySelector("#answer");

  const every = async (type) => {
    const end = new Date(Date.now() + 60_000);
    const start = new Date(end.getTime() - 7 * 86_400_000);
    const records = [];
    let page;
    do {
      page = await health.read(type, start, end, page?.pageToken);
      records.push(...page.records);
    } while (page.pageToken);
    return records;
  };

  const asks = {
    allow: async () => {
      const { granted, history } = await health.request(TYPES);
      return `allowed ${granted.length} history ${history}`;
    },
    read: async () => {
      const found = [];
      for (const type of TYPES) found.push(...await every(type));
      const counts = TYPES.map((t) => `${t} ${found.filter((r) => r.recordType === `${t}Record`).length}`);
      const origins = [...new Set(found.map((r) => r.metadata.dataOrigin))].sort();
      const resting = found.filter((r) => r.recordType === "RestingHeartRateRecord").map((r) => r.beatsPerMinute);
      return `${counts.join("; ")}; from ${origins.join(",")}; resting ${resting.join(",")}`;
    },
    token: async () => {
      localStorage.setItem("token", (await health.changesToken(TYPES)).token);
      return "token taken";
    },
    changes: async () => {
      const { changes, token } = await health.changes(localStorage.getItem("token"));
      localStorage.setItem("token", token);
      const upserts = changes.filter((c) => c.upsert);
      return `upserts ${upserts.length} from ${[...new Set(upserts.map((c) => c.upsert.metadata.dataOrigin))].join(",")}`;
    },
  };

  const say = (id, text) => { screen.querySelector(`#${id}`).textContent = text; };
  const listeners = Object.entries(asks).map(([id, ask]) => {
    const button = screen.querySelector(`#${id}`);
    const run = async () => {
      answer.textContent = "asking";
      try { answer.textContent = await ask(); } catch (e) { answer.textContent = e.name; }
    };
    button.addEventListener("click", run);
    return () => button.removeEventListener("click", run);
  });
  health.status().then((s) => say("status", s.status), (e) => say("status", e.name));
  return () => listeners.forEach((off) => off());
}
