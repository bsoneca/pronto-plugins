// Opens the app's own native code (navigator.bridges) and writes what it said and answered, for the scenarios.
export default function mount(screen, { signal }) {
  const say = (id, text) => { screen.querySelector(`#${id}`).textContent = text; };
  const open = async (name, limit, leaving) => {
    say("answer", "asking");
    say("said", "");
    const left = new AbortController();
    const onMessage = ({ kind }) => { say("said", kind); if (leaving) setTimeout(() => left.abort(), 8000); };
    try {
      const { outcome, session, width, height } = await navigator.bridges.open(name, { session: "demo", limit }, { onMessage, signal: AbortSignal.any([signal, left.signal]) });
      say("answer", outcome === "finished" ? `${outcome} ${session} ${width}x${height}` : outcome);
    } catch (e) {
      say("answer", e.permanent ? `${e.name} for good` : e.name);
    }
  };
  const taps = {
    open: () => open("camera", 60_000),
    brief: () => open("camera", 1500),
    leave: () => open("camera", 60_000, true),
    other: () => open("microphone", 60_000),
    settings: () => navigator.bridges.settings(),
  };
  const listeners = Object.entries(taps).map(([id, tap]) => {
    const button = screen.querySelector(`#${id}`);
    button.addEventListener("click", tap);
    return () => button.removeEventListener("click", tap);
  });
  return () => listeners.forEach((off) => off());
}
