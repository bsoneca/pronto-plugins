// pronto-lessons' step engine: pure, no DOM, no network (lessons/README.md). A lesson is one chapter of a course's
// part played on an opaque board that the app's adapter owns:
//
//   adapter = { start(setup), legal(board, gesture), token(gesture), apply(board, token), render(board) }
//
// `start(setup)` is the board before any ply, from the chapter's opaque `setup` (absent: `start()` as ever); `legal` says whether a gesture may be tried at all; `token(gesture)` is the
// move's token (an opaque string the server compares); `apply` returns the board after a token, never changing the one
// it was given (so a take-back is keeping the old one); `render` draws a board.
//
// The page holds no answer: the chapter it is given has `plies` (how many the script has) and `shown`, never the moves,
// and the server judges every move (`server.move(step, token, attempt)`, a promise of the row as lessons.view makes it). The row's
// `played` is the plies on the board so far, the player's and the other side's replies, up to its `step`.
//
// State: { step, wrongs, step_wrongs, pool_said, hints, budget, done } (`hints` and `budget` the row's: the hints taken this attempt, and what the app's budget hook says is left, null for a course without one). `step` is the ply the next move is expected at (an index into
// the script); `wrongs` counts every wrong move of the chapter, `step_wrongs` those at this step. They are the row's, so
// the complaint a wrong move gets survives a reload.

const enc = new TextEncoder();

/** FNV-1a, 32 bits, of the text's UTF-8 bytes: h = 2166136261; per byte h = ((h ^ b) * 16777619) mod 2^32. */
/** A fresh attempt id: `crypto.randomUUID()`, which only a secure context has, else 16 random bytes as hex. */
function attemptId() {
  if (typeof crypto.randomUUID === "function") return crypto.randomUUID();
  return Array.from(crypto.getRandomValues(new Uint8Array(16)), (b) => b.toString(16).padStart(2, "0")).join("");
}

/** FNV-1a, 32 bits, of the text's UTF-8 bytes: h = 2166136261; per byte h = ((h ^ b) * 16777619) mod 2^32. */
export function fnv1a(text) {
  let h = 0x811c9dc5;
  for (const b of enc.encode(text)) h = Math.imul(h ^ b, 0x01000193) >>> 0;
  return h;
}

/** mulberry32: a small deterministic PRNG, a function of a 32-bit seed giving floats in [0, 1). */
function mulberry32(seed) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

// Cycle c's own shuffle: Fisher-Yates of 0..n-1 by mulberry32 seeded with seed XOR (c * 0x9e3779b1) mod 2^32.
function shuffle(seed, n, cycle) {
  const rand = mulberry32((seed ^ Math.imul(cycle, 0x9e3779b1)) >>> 0);
  const p = Array.from({ length: n }, (_, i) => i);
  for (let i = n - 1; i > 0; i--) {
    const j = Math.floor(rand() * (i + 1));
    [p[i], p[j]] = [p[j], p[i]];
  }
  return p;
}

/**
 * The permutation of 0..n-1 that the pool's picks of cycle `cycle` follow (pool picks 0..n-1 are cycle 0, n..2n-1
 * cycle 1, ...). Each cycle is its own shuffle, so no line repeats until all n were said. The boundary is fixed so that
 * none is said twice in a row across a wrap: when cycle c's first would equal cycle c-1's (already fixed) last, its
 * first two places are swapped (the second differs from the first, so the new first differs from that last). For
 * n >= 3 only the first two places ever change, so a cycle's last is the shuffle's own; for n = 2 the swap moves the
 * last too, which the next cycle's check then reads (it always compares with the fixed cycle before it).
 * Deterministic: seed, n and cycle alone decide.
 */
export function permutation(seed, n, cycle = 0) {
  let p = shuffle(seed, n, 0);
  for (let c = 1; c <= cycle; c++) {
    const last = p[n - 1];
    p = shuffle(seed, n, c);
    if (n > 1 && p[0] === last) [p[0], p[1]] = [p[1], p[0]];
  }
  return p;
}

/**
 * The teacher's line for a wrong move: {line, pool}, `line` a #Line (one text per locale), `pool` whether it came from
 * the part's pool (the caller then counts it in `pool_said`). `step` is the ply, `stepWrongs` the wrong moves at this
 * ply counting this one (>= 1), `poolSaid` the pool lines said before this one in the chapter.
 * While the ply has its own `wrong` lines they come in order (the k-th wrong move at the ply says the k-th); then the
 * pool: pool[perm[poolSaid mod N]], perm = permutation(fnv1a(`${course.id}/${chapter.id}`), N, floor(poolSaid / N)).
 * Own lines do not advance `poolSaid`, so the pool's picks are consecutive whatever mixes in: none repeats until all N
 * were said, and none twice in a row, across wraps too.
 */
export function pick(course, part, chapter, step, stepWrongs, poolSaid) {
  const own = chapter.steps?.[step]?.wrong ?? [];
  if (stepWrongs >= 1 && stepWrongs <= own.length) return { line: own[stepWrongs - 1], pool: false };
  const pool = part.complaints;
  const n = pool.length;
  const perm = permutation(fnv1a(`${course.id}/${chapter.id}`), n, Math.floor(poolSaid / n));
  return { line: pool[perm[poolSaid % n]], pool: true };
}

/**
 * A lesson on a chapter, resumed at `state`, a server row ({step, wrongs, step_wrongs, pool_said, over, played}, as
 * lesson_start and lesson_move return it). `server.move(step, token, attempt)` returns a promise of the row after the move (a budget course's server also has `server.hint(step)`, the row with a `token`).
 * Methods: `state()`, `board()`, `busy()`, `play(gesture)` (async), `hint()` (async, budget courses), `reconcile(row)`.
 */
export function createLesson({ course, part, chapter, adapter, server, state }) {
  let board = adapter.start(chapter.setup);
  let s = { step: 0, wrongs: 0, step_wrongs: 0, pool_said: 0, hints: 0, budget: null, done: false };
  let inflight = false;
  // The attempt id of the move being sent (PRONTO-2950): fresh for each move played, kept while its call failed, so that the same gesture
  // played again at the same ply (the answer was lost) is the same attempt, and the server does not judge or spend it twice.
  let pending = null;

  // Put the lesson at the server's row: the board from the plies it says were played, the counters its own.
  const adopt = (row) => {
    board = adapter.start(chapter.setup);
    for (const token of row.played ?? []) board = adapter.apply(board, token);
    s = { step: row.step ?? 0, wrongs: row.wrongs ?? 0, step_wrongs: row.step_wrongs ?? 0, pool_said: row.pool_said ?? 0, hints: row.hints ?? 0, budget: row.budget ?? null, done: row.over === true };
    adapter.render(board);
  };
  adopt(state ?? {});

  return {
    state: () => ({ ...s }),
    board: () => board,
    busy: () => inflight,

    /**
     * Send a gesture to the server and show its answer: {kind: 'busy' | 'done' | 'illegal'} without asking it (a move in
     * flight makes the next one busy, a finished chapter is done), else {kind: 'right', say, replies, done},
     * {kind: 'wrong', line, tried, board} or {kind: 'stale'}. Right: the move and the replies from the row's `played`
     * are applied. Wrong: the board stays (`tried` is the one after the move, only to be shown), the counters are the
     * server's. Stale (the server's verdict: a step that is not the row's, or a chapter already over): nothing is judged and the server's row is adopted.
     * The grade is the row's `verdict` alone; a failed call, or an answer with no verdict, throws, the lesson as it was.
     */
    async play(gesture) {
      if (inflight) return { kind: "busy" };
      if (s.done) return { kind: "done" };
      if (!adapter.legal(board, gesture)) return { kind: "illegal" };
      const token = adapter.token(gesture);
      const ply = s.step;
      if (!(pending && pending.ply === ply && pending.token === token)) pending = { ply, token, id: attemptId() };
      const attempt = pending.id;
      inflight = true;
      let row;
      try {
        row = await server.move(ply, token, attempt);
      } finally {
        inflight = false;
      }
      pending = null;
      // A reconcile that landed while the move was out moved the lesson on: the server's row is the one to show.
      if (s.step !== ply) {
        adopt(row);
        return { kind: "stale" };
      }
      // The server's verdict is the only grade: `right` (it took this call's token, the script's or a step's `also`), `wrong`, or `stale` (the step was not
      // the row's, or the chapter was over: nothing judged, the row as it stands, so no token, a mate included, is right there). The page infers nothing
      // from the row having moved on, and a row with no verdict is an error, never a guess.
      if (row.verdict === "stale") {
        adopt(row);
        return { kind: "stale" };
      }
      if (row.verdict !== "right" && row.verdict !== "wrong") throw new Error("lessons: the server gave no verdict");
      if (row.verdict === "right") {
        // The server took the token at this ply and went on to the player's next ply (or the end): the row's own plies are the board.
        const played = row.played ?? [];
        board = adapter.start(chapter.setup);
        for (const t of played) board = adapter.apply(board, t);
        s = { step: row.step, wrongs: row.wrongs, step_wrongs: row.step_wrongs, pool_said: row.pool_said, hints: row.hints ?? 0, budget: row.budget ?? null, done: row.over === true };
        adapter.render(board);
        return { kind: "right", say: chapter.steps?.[ply]?.say ?? null, replies: played.slice(ply + 1), done: s.done };
      }
      // Wrong: the server counted it, so the line comes from its counters (a pool line was said when step_wrongs went past the ply's own).
      const own = chapter.steps?.[ply]?.wrong?.length ?? 0;
      const pool = row.step_wrongs > own;
      const { line } = pick(course, part, chapter, ply, row.step_wrongs, row.pool_said - (pool ? 1 : 0));
      s = { ...s, wrongs: row.wrongs, step_wrongs: row.step_wrongs, pool_said: row.pool_said, hints: row.hints ?? s.hints, budget: row.budget ?? s.budget };
      // The take-back: the board after the wrong move is only shown (`tried`); ours is the one before it.
      return { kind: "wrong", line, tried: adapter.apply(board, token), board };
    },

    /**
     * A hint at the lesson's step, for a budget course (`course.budget`; any other answers null without asking): the server's token for the
     * ply, or null when the course has no budget, the chapter is over, or the server's row is for another step (adopted). A call in flight
     * throws, as does a server with no `hint`. The row's `hints` and `budget` are shown
     * (a repeat at the same step is free, the server's say). A refusal (no hints left) throws, the lesson as it was.
     */
    async hint() {
      if (course.budget !== true || s.done) return null;
      if (inflight) throw new Error("lessons: a call is in flight");
      if (typeof server.hint !== "function") throw new Error("lessons: a budget course's server has no hint(step)");
      const ply = s.step;
      inflight = true;
      let row;
      try {
        row = await server.hint(ply);
      } finally {
        inflight = false;
      }
      // A reconcile that landed while the hint was out moved the lesson on: its state stands, the reply (for the ply asked) is dropped.
      if (s.step !== ply) return null;
      // A row for another step (a stale page): the server's row is the one to show.
      if (row.step !== ply) {
        adopt(row);
        return null;
      }
      s = { ...s, hints: row.hints ?? s.hints, budget: row.budget ?? s.budget };
      return typeof row.token === "string" ? row.token : null;
    },

    /** The server's row wins: the same step adopts its counters and keeps the board, another rebuilds the board from its `played`. */
    reconcile(row) {
      if (row.step === s.step) s = { ...s, wrongs: row.wrongs ?? s.wrongs, step_wrongs: row.step_wrongs ?? s.step_wrongs, pool_said: row.pool_said ?? s.pool_said, hints: row.hints ?? s.hints, budget: row.budget ?? s.budget, done: row.over === true };
      else adopt(row);
      return { ...s };
    },
  };
}
