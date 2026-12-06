# pronto-lessons

Guided lessons for any app (PRONTO-1454; design in pronto's `docs/designs/PRONTO-1454.md`). L1 is the course
schema and the step engine; L2 (below) is the database half and the emitter; L3 ("Installing") is the installer.

## Shape (`schema.cue`, package `lessons`)

`#Course{id, flag, locales, hint.price, guests (default false), parts}`, `#Part{id, teacher, army, side, player: 0|1, reward, bonus,
complaints (>= 8), chapters}`, `#Chapter{id, moves, shown, setup?, claim, intro, outro, steps}`. A move is an opaque string
token; `steps` is keyed by ply (`"2": {say, wrong, also}`). `setup` is an opaque string of at most 128 characters that the page hands the
adapter's `start`. `also` is a list of other tokens the ply accepts as right, none the ply's own nor repeated: the database judges the token
or any of `also`, and the script goes on as written (the row's `played` is the script's plies, not the token the player gave). An `also`
token is an answer, so it is as unspoken as the move (`_noTokenSpoken`). Every line is a `#Line`, closed over the course's `locales`: a
missing or extra translation fails `cue vet`. `example.cue` is a small valid course.

**No line names a move the player has yet to find** (PRONTO-1736). The page holds no answer, but every line of every chapter ships
whole in the message catalogues, so a line that named a move would hand it over whenever it is read. `cue vet` therefore refuses a
course where any line (intro, outro, `say`, `wrong`, the complaints of any part) contains, in any locale and whatever its case, the
token of a ply the player moves (from `shown` on, any chapter: `_noTokenSpoken`). It sees only the tokens as written: an app whose
players read moves in another notation (Bonk Chess: SAN) adds its own check of that notation as a unit case.

## Adapter contract (`app/lessons.js`)

The app supplies five functions over an opaque board:

- `start(setup)` the board before any ply, from the chapter's `setup` (absent: called with nothing, the old `start()`)
- `legal(board, gesture)` may this gesture be tried
- `token(gesture)` the move's token, compared as a string
- `apply(board, token)` the board after the token (never mutates)
- `render(board)` draw it

## Loop

`createLesson({course, part, chapter, adapter, server, state})`: the page holds no answer (PRONTO-1711). The built page's
chapter has `plies` (the script's length) and `shown`, never the moves; the database judges, and a server row
(`lessons.view`) carries `played`, the plies on the board up to its `step` and none after. `state` is the row the lesson
starts at (`lesson_start`'s). `play(gesture)` is async: it sends `server.move(step, token)` and shows the answer. The grade is the row's `verdict` alone, which `lesson_move` gives (a row with none throws). Right
(the server took the token, the script's or an `also`): the move and the replies after it, up to the row's step, are drawn. Wrong:
the board keeps (take-back, `tried` is the one after the move, only to be shown) and the counters are the server's. Stale (a step that is not the row's, or a chapter already over,
never right, a mate included): nothing is judged and the row is adopted. A move in flight makes the next `play` `busy`;
a failed call throws and leaves the lesson as it was. `pick` gives the line: the ply's own `wrong` lines in order, then
`pool[perm[(wrongs-1) mod N]]`, `perm` a Fisher-Yates shuffle seeded by FNV-1a of `course/chapter` per cycle, with the
boundary fixed so no line repeats before all N were said or twice in a row (algorithm in the code's comments).
`reconcile(row)`: when the row's step differs, it wins and the board is rebuilt from its `played`. A step the page is told has `also` (`steps[ply].also === true`, never which tokens) is graded like any other: by the verdict; the board is then the server's plies.
a token reaches the page (`lesson_hint`, paid).

## Cases

`tests/unit/lessons.cue` (suite `lessons`), on a toy adapter (`tests/unit/lessons_toy.js`):

    deno test --allow-read --allow-env --allow-run --allow-net --allow-write tests/unit.ts -- lessons
    cue vet -c ./lessons && cue fmt --check ./lessons

## L2: the database (PRONTO-1455)

Files (`lessons/app/`, copied into an app by L3, `__PACKAGE__` the app's): `lessons_spec.cue` (the app's `lessons: courses:`
and the migration's name, written once), `lessons_plugin.cue` (the `LessonProgress` entity, the plugin's migration, the
emitter's outputs), `lessons.sql` (the functions, a raw migration replayed at every release), `lessons.nu`
(`lessons write --sql <file> --js <file> [--messages messages]`). `schema.cue` sits in the app's package beside them.

- **Progress** is `public.lesson_progress`, one row `<account>/<course>/<chapter>`; a session reads its own and writes none
  (trigger `lesson_progress_read_only`: only the role that owns the table, the one the functions run as, may write it; no session role, no service role). The migration also makes the ledger `lessons.paid(owner, entry)`, one row an
  entry, in a schema no session reaches.
- **Functions** (`app_user` only, never `anon`; SECURITY DEFINER, `search_path` pinned; the account is `auth_uid()`, never an
  argument), each returning json `{course, chapter, part, step, wrongs, step_wrongs, pool_said, hinted, done, over}` (`lesson_move`'s adds `verdict`: `right` when it took this call's token, the script's or an `also`, `wrong` for another, `stale` for a step that is not the row's or a chapter already over, which changes nothing and is never right, a mate included; the engine grades by it alone):
  `lesson_start(course, chapter)`, `lesson_move(course, chapter, step, token)`, `lesson_hint(course, chapter, step)` (adds
  `token`). A move at a step other than the row's, or after the end, changes nothing and returns the row.
- **Refusals**, in this order: a guest (no account, or a `guest` claim that is anything but `false`, or the upstream runtime's `acr` claim of `"0"`) `42501 lessons: a guest has no lessons`, unless the course says `guests: true` (and an account exists): then the gate lets a guest through and the app's price hook decides (NULL or negative: `not for this plan`). A course that does not say it, or does not exist, refuses a guest as before. The hooks are not told the caller is a guest (they may read `request.jwt.claims`): an app that sets `guests: true` on a course that pays a reward keeps guests from farming it in its own `price` and `reward`; unknown course or chapter,
  a name over 64 characters `22023 lessons: no such chapter`; the course's flag off for the account `42501 lessons:
  unavailable`; the plan's price NULL or negative `42501 lessons: not for this plan`; `lesson_start` of a locked chapter
  (the one before in its part, or for a part's first, every chapter of the part before, not done) `23514 lessons: locked`;
  `lesson_move`/`lesson_hint` on a chapter never started `23514 lessons: not started`; a negative step or a token over 64
  characters `22023` (a step past the script, as after a shortened spec, returns the row unchanged). Finishing a part's
  chapters locks the account's rows of the part first, so the bonus is paid exactly once when two finishes race. Everything is read before anything is charged; the charge is last, in the call's transaction.
- **Entries**, once each through the ledger (a row goes in first, the hook is called only when it did): `lesson/<course>/<chapter>/open`
  (the tier's price, at a chapter's first start), `lesson/<course>/<chapter>/<step>` (a hint, the course's `hint.price`; bought
  for good, a replay included), `lesson/<course>/<chapter>/done` (the part's `reward`), `lesson/<course>/<part>/bonus` (the
  part's `bonus`, when its last chapter is done). An amount of 0 is recorded and calls nothing.
- **The app's hooks**, schema `lessons_app` (revoked from PUBLIC, never granted to a session): `price(who uuid, course text) returns int`
  (NULL or negative: this tier may not open lessons; the course is the one asked for, so a price may differ by course), `pay(who uuid, entry text, amount int) returns void` (raises when the
  account is short; the raise rolls the whole call back), `reward(who uuid, entry text, amount int) returns int`. The plugin's
  migration creates stubs that raise `0A000 lessons: the app defines lessons_app.<name>` only where no hook exists, so the
  app's own are never replaced, whichever migration runs first. The app's hook migration is `DROP FUNCTION IF EXISTS` then
  `CREATE FUNCTION` (the price's also drops the one it had before the course was an argument: `DROP FUNCTION IF EXISTS lessons_app.price(uuid);` before creating the new one, a changed signature as pronto's AGENTS.md says, #619), then `REVOKE ALL ... FROM PUBLIC` again (a CREATE gives PUBLIC its EXECUTE back), for each of the three.
- **Budget** (`budget: true` on a course; a course that does not say it does exactly what it did): the app limits what a player may lose and ask for, through two more hooks of
  `lessons_app`, `budget(who uuid, course text) returns jsonb` (what is left, e.g. `{"lives": 3, "hints": 2}`; a key absent or null is unlimited, `{}` everything) and
  `spend(who uuid, course text, kind text, entry text) returns void` (`kind` is `'life'` or `'hint'`; `entry` is the move's ledger entry, `lesson/<course>/<chapter>/<step>`, the same the hint's `settle` names, so a hook that charges or records per move never guesses which chapter's row the call holds; it names the move, not the spend: every wrong move at a step, a hint there and a replay's spends carry the same entry, so key on `(entry, kind)` and a counter of your own, never on the entry alone; an app whose hook had the three-argument form drops it, `DROP FUNCTION IF EXISTS lessons_app.spend(uuid, text, text)`, beside the drop of the four-argument one before its `CREATE`; a raise refuses it and rolls the call back). **`spend` must lock its own row** (`FOR UPDATE`) **and raise when nothing is left**: the gate's lives check only answers early, since two parallel wrong moves can both pass it. The `budget` stub limits nothing (`{}`); the `spend` stub raises `0A000 lessons: the app defines lessons_app.spend` like the price, pay and reward stubs, so a budget course never runs unspent on stubs. Both are made by
  `lessons.sql` only where the app has none, so an app's own is never replaced; the app's hook migration is `DROP FUNCTION IF EXISTS` then `CREATE FUNCTION` then `REVOKE ALL ... FROM PUBLIC` again, as above.
  For a budget course: the gate reads `budget()` and `lesson_start` and `lesson_move` raise `23514 lessons: no lives` when its `lives` is a number at or below 0 (`lesson_hint` is not refused for it);
  a wrong `lesson_move` calls `spend(who, course, 'life', entry)` before it counts the move; `lesson_hint` calls `spend(who, course, 'hint', entry)` and adds 1 to the row's `hints` when the move is one not yet
  hinted this attempt (`hinted <> step`), and a second ask at the same move is free (its ledger entry is still recorded, at the course's `hint.price`, which `schema.cue` makes 0 for a budget course); at zero lives even a stale move says `no lives`, not `stale` (the gate comes first); a replay of a done
  chapter resets `hints` with `hinted`. The returned row adds `hints` and, for a budget course, `budget` (the hook's answer read again after a spend). **The column** `lesson_progress.hints int NOT NULL DEFAULT 0` is
  added by `lessons.sql`, raw and idempotent, where it is missing: it is not in the pgroll migration (which an app has applied and never edits) nor in the `LessonProgress` entity, so pronto's generate emits nothing for it.
  **Under the lock** (PRONTO-2949): the budget is read by `lesson_start`, `lesson_move` and `lesson_hint` after they hold the progress row (`FOR UPDATE`), never in the gate, so the `no lives` check and the balance a call answers are the ones its own state gives: with one life left, a correct move that waited behind a wrong one is refused `no lives`, and a second request for the same hint answers the balance after the first's spend, also on the already-hinted path. A move at zero lives still says `no lives` before `stale`, but after `not started`; `lesson_start` at zero lives answers its `locked` and `not started`-type checks (a chapter locked behind another) before `no lives`, since the lives are read under the row's lock, after them. **Budget reads and spends for one account are serialized by an advisory lock** (`pg_advisory_xact_lock(hashtextextended('lessons/budget/' || who, 0))`), taken by `lesson_start`, `lesson_move` and `lesson_hint` of a budget course before their first progress-row lock: the app's budget is per account, across parts and courses, so a row lock alone would let a correct move in another part read a life that a parallel wrong move is spending. **The hook must answer a json object**: SQL NULL or a json that is no object (array, scalar), at any read (those after a spend too), is refused with `22000 lessons: the budget hook must answer a json object (use {} for unlimited), ...` and takes the call with it; only an explicit `{}` is unlimited (an app that answered NULL for "nothing to limit" now says `{}`). The page's `hint()` drops a reply that comes after a `reconcile` moved the lesson to another step (it keeps the reconciled state and answers null).
  **The attempt** (PRONTO-2950): `lesson_move(course, chapter, step, token, attempt text DEFAULT NULL)`. The page (`createLesson`, `crypto.randomUUID()`) sends a fresh id for each move it plays and keeps it while the call failed, so the same gesture played again at the same ply is the same attempt; `server.move(step, token, attempt)`. The row keeps the ids of the wrong moves judged at the current ply in `lesson_progress.step_attempts text[]` (every one until the ply advances, never one dropped, since a dropped id's retry would be counted again; past 256 at one ply a new wrong guess is refused with `lessons: too many guesses`, a right move never), added by `lessons.sql` raw and idempotent like `hints` (never in the pgroll migration or the entity; it drops the never-released `last_attempt`); it is emptied when the ply advances and by a replay of a done chapter, so a retry after another tab guessed at the same ply is still told back, not counted again. Any id in that list again at the row's step returns the row without judging or spending (`verdict: 'wrong'`, since a right move would have moved the step); a new id is a new guess; no id (NULL) is no protection; an id over 64 characters is `bad move`. The 4-argument `lesson_move` of an earlier release is dropped at the replay (`DROP FUNCTION IF EXISTS` for both signatures), so no overload lingers; a call with four arguments still resolves to the new one.
  The page's `createLesson` state carries `hints` and `budget`, and its `hint()` (a budget course's only, null for another or a finished chapter or a row for another step, a throw for a call in flight or a server with no `hint`; `server.hint(step)` is a promise of the row `lesson_hint` returns) answers the server's token, or null.
- **Emitter**: `lessons write` writes `lessons.spec()` (a raw migration: tokens, plies, flag, prices, rewards, and `guests` and each ply's `also` where a course has them; no words), the
  page's `courses` (every line a message key `lesson_<course>_ch_<chapter>_intro|_outro|_<ply>_say|_<ply>_wrong_<i>`,
  `lesson_<course>_part_<part>_complaint_<i>`) and those keys' lines in each `messages/<locale>.json`: every `lesson_<course>_*`
  entry dropped and written again as the file's last, the rest untouched. A course id that begins another's (`toy`,
  `toy_saga`) shares the dropping. Tokens may not contain `$spec$` or exceed 64 characters; course and chapter ids at most 60; rewards, bonuses and the hint price at most
  2147483647 (the hooks' `int`); no two message keys may be the same (`a` with a chapter `b_ch_c` and `a_ch_b` with `c` say one key: refused);
  a locale is `^[a-z]{2}(-[A-Z]{2})?$`. A catalogue must be laid out as JSON.stringify(_, null, 2) does (an empty `{}` is fine); any other
  layout is an error, never a second copy of an entry. `tests/unit/lessons_db.js`'s `rewrite` is a copy in JS of `lessons.nu`'s `catalogue`
  (nu is not what the unit cases run): change both together.
- **The migration's name** `_lessonsMigration: "lessons_01"` in `lessons_spec.cue` is a default; the installer stamps the app's own (L3).

Cases: `tests/unit/lessons.cue` (suite `lessons`), the database on PGlite (`tests/unit/lessons_db.js`) over
`tests/unit/fixtures/lessons_course.cue`.

## L3: Installing, and how an app opts in (PRONTO-1456)

```sh
<this repo>/bin/pronto-lessons <app-dir> [<module-path>] [--migration <name>]   # lessons/lessons.js unless named
./saytw generate && ./saytw lint
```

The app must already hold pronto-flags (`flags_plugin.cue`, from `bin/pronto-flags <app-dir>`): a course names a flag and the
database refuses a chapter whose flag is off for the account, so the installer refuses an app without it, naming
`bin/pronto-flags`, and writes nothing (every refusal comes before the first write). A re-run changes nothing. A headed `*_lessons.sql` or `*_lessons_spec.sql` in `services/database/migrations/` is refused as an earlier install's copy, except the two names `_lessonsRawNames` holds: generate writes those itself. The module path
is a `.js`, `.mjs` or `.ts` inside the app and never another file the installer writes; a file already there that is not
pronto-lessons' (no header) is never overwritten.

| Path in the app | |
| --- | --- |
| `lessons/lessons.js`, or the path named | the page's step engine (`createLesson`), with a header naming the pronto-plugins commit it was generated from (`generated from bsoneca/pronto-plugins@<12 characters>`); regenerated |
| `lessons_spec.js` beside it | the page's courses; a stub `export const courses = {}` at install (written once), then generate's |
| `lessons_plugin.cue`, `lessons_schema.cue` | the `LessonProgress` entity, the plugin's pgroll migration, the emitter's outputs and the raw migrations' list; `schema.cue` as the app's, package renamed; regenerated |
| `pronto/lessons.cue`, `lessons/lessons.nu` | the generate step: `lessons write` writes `lessons/lessons_spec.sql`, `lessons_spec.js` and the lines in `messages/<locale>.json` |
| `lessons/lessons.sql` | the functions (L2's `lessons.sql`); regenerated; both SQL files start with `SET lock_timeout = '5s'; SET statement_timeout = '30s';`, which pronto's `lint sql` requires of every replayed file |
| `lessons/lessons_spec.sql` | `lessons.spec()`, written by generate from the courses; written once at install for no courses (the same text the emitter makes of `courses: {}`), so the first `./saytw generate` finds the raw migration pronto's step reads before the lessons step has run |
| `lessons_spec.cue` | written once, then the app's: `lessons: courses: {}`, `_lessonsMigration` and `_lessonsRawNames` |

Nothing goes into `services/database/migrations/`: that folder is pronto generate's output. The two SQL files are **raw
migrations the app declares**, `code: state: rawMigrations: [{name: <spec>, src: "lessons/lessons_spec.sql"}, {name: <fns>, src:
"lessons/lessons.sql"}]`, which the release replays and the Dockerfiles copy. `lessons_plugin.cue` sets that field itself when no
other CUE of the app does; two lists of one field cannot be unified, so an app that already lists its own `rawMigrations` adds
`_lessonsRawMigrations` to that list (`list.Concat([[...its own], _lessonsRawMigrations])`), and the installer says so until it does.

**The names** are stamped once into `lessons_spec.cue` and reused verbatim by every re-run, whatever the app adds later: the raw
ones `<n>_lessons_spec.sql` and `<n+1>_lessons.sql`, n one more than the highest `name: "NNN_x.sql"` the app's CUE lists (pronto's
`950_fixture.sql` aside), at that width (100 and 101 when it lists none). At three digits the numbers stay **below 800**, since pronto's
schema reserves every raw name starting with `8` (but `802_signals.sql`): the 8xx and 950 names are ignored, and the next two numbers
above the highest name below 800 are taken, or, when fewer than two remain there, the two highest free numbers below 800 (Bonk Chess,
whose highest is 799, gets 793 and 796); fewer than two free numbers is refused, naming them in `lessons_spec.cue` by hand; the pgroll migration `<m>_lessons`, m one more than the
highest of the app's own pgroll names (`_xMigration: "NN_x"`, `migrations: "NN_x"`) at that width, a sequence of its own. When the
app names no pgroll migration, `--migration <name>` gives it; a number that would need more digits than the width is refused.

**The write guard.** The progress table is written by the plugin's functions alone. On a live upgrade pronto's schema job commits the
table's grants and the owner's write policies before pgroll applies the plugin's migration (which makes the read-only trigger), and
the raw migrations replay in between; `lessons.sql` therefore revokes `INSERT, UPDATE, DELETE, TRUNCATE` on `public.lesson_progress`
from `app_user`, `anon` and `service` (those that exist) and makes the trigger when it is missing, at every replay. It needs the table
to exist (its functions take the row type), which the app's own migrations guarantee. Rows written in a window before the guard are
not touched: **an app upgrading from a state without the guard should check `lesson_progress` for rows no function wrote** (unlocks,
steps or counters nobody played) and decide what to do with them.

### How an app opts in

1. Has pronto-flags, then adds the plugin with `bin/pronto-lessons <app-dir>` (and lists the raw migrations if it has its own list).
2. Supplies the content: its courses in `lessons_spec.cue` (`lessons: courses: <id>: {...}`, held to `#Course`, each naming its flag), and
   `./saytw generate`.
3. Writes the board adapter for its page, `{start, legal, token, apply, render}` (the contract above), and calls
   `createLesson({course, part, chapter, adapter, server, state})` with `courses` from `lessons_spec.js`, `state` the row
   `lesson_start` returned and `server.move(step, token)` a promise of the row `lesson_move` returns. The page holds no move
   (no `moves`, no `claim`), but the lines of the message catalogues ship whole: no line may name a move the player moves
   (`cue vet` checks the tokens as written, not other notations: add a unit case for those).
4. Defines the three SQL hooks in a raw migration of its own, named after the plugin's two, in schema `lessons_app`:
   `price(who uuid, course text) returns int` (the pgroll migration's stub is still the one-argument `price(uuid)`, so every app's price migration does `DROP FUNCTION IF EXISTS lessons_app.price(uuid);` and `DROP FUNCTION IF EXISTS lessons_app.price(uuid, text);` before the `CREATE`: until it does, the plugin's replay (`lessons.sql`) puts `price(uuid, text)` in front of the `price(uuid)` the app has, a stub that refuses with `0A000` or the app's own of before, so lessons keep the price they had and none runs unpriced; the pgroll migration is never edited once an app has applied it (it still makes the stub `price(uuid)`)), `pay(who uuid, entry text, amount int) returns void`, `reward(who uuid, entry text, amount
   int) returns int`; each `DROP FUNCTION IF EXISTS` then `CREATE FUNCTION`, then `REVOKE ALL ... FROM PUBLIC` again (a CREATE gives
   PUBLIC its EXECUTE back).
5. Flips the course's flag with pronto-flags when it is to go live; the plugin changes nothing a player sees before.

Cases: `tests/unit/lessons.cue` (installer cases run `lessons/install.ts` on a temporary app, `tests/unit/lessons_install.js`).
