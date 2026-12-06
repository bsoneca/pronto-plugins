SET lock_timeout = '5s';
SET statement_timeout = '30s';
-- pronto-lessons' functions (lessons/README.md, "L2"): the player's whole write path. A raw migration, replayed at every
-- release: a function whose signature changes is dropped before it is created.
--
-- Every function that a session can call is SECURITY DEFINER with a pinned search_path (pg_catalog, then pg_temp last: no
-- schema of the app's can shadow a name) and qualifies every relation and function; EXECUTE goes to app_user alone, never anon, never PUBLIC. Who is asked of the session
-- (public.auth_uid()), never of an argument, so nobody plays as another. The tables are written by these functions
-- only (the lesson_progress_read_only trigger, lessons_plugin.cue).
-- The courses are read from lessons.spec() (the generated _lessonsOut.sql), the prices from the app's hooks
-- lessons_app.price(who, course), pay and reward.

CREATE SCHEMA IF NOT EXISTS lessons;
REVOKE ALL ON SCHEMA lessons FROM PUBLIC;

-- The progress table is written by the functions below alone. pronto's schema job grants the table's writes and the owner's
-- write policies (from the entity) before the plugin's pgroll migration, which makes the read-only trigger, has run, so this
-- file closes that window itself, at every replay: (a) the session roles lose every write on the table (the functions are
-- SECURITY DEFINER and run as its owner, which keeps its own), (b) the trigger is made when it is missing. The trigger function
-- is the pgroll migration's (lessons_plugin.cue, `_lessonsUp`): keep both texts the same. Before the table exists, as on a first
-- replay, there is nothing to guard. Rows written in the window are not touched: an app upgrading from a state with no guard
-- checks public.lesson_progress itself (lessons/README.md).
CREATE OR REPLACE FUNCTION lessons.progress_read_only() RETURNS trigger LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $f$
BEGIN
  IF current_user <> (SELECT pg_catalog.pg_get_userbyid(c.relowner) FROM pg_catalog.pg_class c WHERE c.oid = TG_RELID) THEN
    RAISE EXCEPTION 'lesson progress is the lessons functions'' to write' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN coalesce(NEW, OLD);
END $f$;
DO $guard$
DECLARE roles text;
BEGIN
  IF pg_catalog.to_regclass('public.lesson_progress') IS NULL THEN
    RETURN;
  END IF;
  SELECT pg_catalog.string_agg(pg_catalog.quote_ident(r.rolname), ', ') INTO roles
    FROM pg_catalog.pg_roles r WHERE r.rolname IN ('app_user', 'anon', 'service');
  IF roles IS NOT NULL THEN
    EXECUTE pg_catalog.format('REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.lesson_progress FROM %s', roles);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_trigger t WHERE t.tgrelid = 'public.lesson_progress'::pg_catalog.regclass AND t.tgname = 'lesson_progress_read_only' AND NOT t.tgisinternal) THEN
    CREATE TRIGGER lesson_progress_read_only BEFORE INSERT OR UPDATE OR DELETE ON public.lesson_progress
      FOR EACH ROW EXECUTE FUNCTION lessons.progress_read_only();
  END IF;
END $guard$;

-- The price hook gained the course (`price(who, course)`) after the pgroll migration that makes its stub had been applied, and an applied
-- migration is never edited: so the migration still makes the stub `price(uuid)`, and this replay makes the new signature where an app has none
-- yet. It stands in front of the hook the app has (its `price(uuid)`, a stub that refuses or the app's own of before), so that lesson calls keep
-- the price they had until the app's own migration drops both and creates `price(uuid, text)`. An app that has the new one is left alone.
DO $price$
BEGIN
  IF pg_catalog.to_regprocedure('lessons_app.price(uuid, text)') IS NULL AND pg_catalog.to_regprocedure('lessons_app.price(uuid)') IS NOT NULL THEN
    CREATE FUNCTION lessons_app.price(who uuid, course text) RETURNS int
      LANGUAGE sql STABLE SET search_path = pg_catalog, pg_temp AS 'SELECT lessons_app.price(who)';
    REVOKE ALL ON FUNCTION lessons_app.price(uuid, text) FROM PUBLIC;
  END IF;
END $price$;

-- The budget (PRONTO-2859): a course that says `budget: true` has the app limit what a player may lose and ask for. The hints a
-- player took in the attempt are counted on the row, `lesson_progress.hints`, added here, raw and idempotent, where it is missing:
-- never in the pgroll migration (an applied one is never edited, and an app's copy of it stays the same bytes). A constant default
-- rewrites nothing. The entity (lessons_plugin.cue) does not list it, so pronto's generate emits nothing for it.
DO $hints$
BEGIN
  IF pg_catalog.to_regclass('public.lesson_progress') IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = 'public.lesson_progress'::pg_catalog.regclass AND a.attname = 'hints' AND NOT a.attisdropped
  ) THEN
    ALTER TABLE public.lesson_progress ADD COLUMN hints int NOT NULL DEFAULT 0;
  END IF;
END $hints$;

-- The attempt (PRONTO-2950): `lesson_progress.step_attempts` holds the ids the page sent with the wrong moves judged at the row's current ply
-- (all of them, never one dropped: a dropped id would let its retry be counted again; past 256 at one ply a new wrong guess is refused, a right move never), so a move sent again (the answer was lost) is told apart from a new guess
-- even when another tab guessed at the same ply meanwhile. It is emptied when the ply advances and wherever the row is reset. Added here like `hints`,
-- raw and idempotent, never in the pgroll migration. `last_attempt` (one id) of an earlier draft never released is dropped where it is found.
DO $attempt$
BEGIN
  IF pg_catalog.to_regclass('public.lesson_progress') IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1 FROM pg_catalog.pg_attribute a
      WHERE a.attrelid = 'public.lesson_progress'::pg_catalog.regclass AND a.attname = 'step_attempts' AND NOT a.attisdropped
    ) THEN
      ALTER TABLE public.lesson_progress ADD COLUMN step_attempts text[] NOT NULL DEFAULT '{}';
    END IF;
    -- Guarded, as the add is: a bare DROP ... IF EXISTS would take the table's ACCESS EXCLUSIVE lock on every replay.
    IF EXISTS (
      SELECT 1 FROM pg_catalog.pg_attribute a
      WHERE a.attrelid = 'public.lesson_progress'::pg_catalog.regclass AND a.attname = 'last_attempt' AND NOT a.attisdropped
    ) THEN
      ALTER TABLE public.lesson_progress DROP COLUMN last_attempt;
    END IF;
  END IF;
END $attempt$;

-- The budget's two hooks, made only where the app has none (an app's own is never replaced). The `budget` stub limits nothing; the `spend`
-- stub refuses (0A000, as the price, pay and reward stubs do), so a budget course never runs unspent on stubs alone:
--   budget(who, course) -> jsonb   what is left, e.g. {"lives": 3, "hints": 2, ...}; a key absent or null is unlimited, `{}` all
--   spend(who, course, kind, entry) one 'life' (a wrong move) or one 'hint' (a new hint at a move) is used; a raise refuses it. `entry`
--                                  is the move's ledger entry, lesson/<course>/<chapter>/<step> (the hint's as settle names it), so a hook
--                                  that charges or records per move never has to guess which chapter's row the call holds; it names the move, not the spend:
--                                  every wrong move at a step, a hint there and a replay's spends carry the same one, so key on (entry, kind)
--                                  and a counter of your own, never on entry alone
CREATE SCHEMA IF NOT EXISTS lessons_app;
REVOKE ALL ON SCHEMA lessons_app FROM PUBLIC;
DO $budget$
BEGIN
  IF pg_catalog.to_regprocedure('lessons_app.budget(uuid, text)') IS NULL THEN
    CREATE FUNCTION lessons_app.budget(who uuid, course text) RETURNS jsonb
      LANGUAGE sql STABLE SET search_path = pg_catalog, pg_temp AS $b$ SELECT '{}'::jsonb $b$;
    REVOKE ALL ON FUNCTION lessons_app.budget(uuid, text) FROM PUBLIC;
  END IF;
  IF pg_catalog.to_regprocedure('lessons_app.spend(uuid, text, text, text)') IS NULL THEN
    CREATE FUNCTION lessons_app.spend(who uuid, course text, kind text, entry text) RETURNS void
      LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $b$
      BEGIN RAISE EXCEPTION 'lessons: the app defines lessons_app.spend' USING ERRCODE = 'feature_not_supported'; END $b$;
    REVOKE ALL ON FUNCTION lessons_app.spend(uuid, text, text, text) FROM PUBLIC;
  END IF;
END $budget$;

-- The ply a script's replies are played to: the next at or after `p_step` that the player moves (the player moves
-- the plies p_step % 2 = p_player), or the end.
DROP FUNCTION IF EXISTS lessons.advance(int, int, int);
CREATE FUNCTION lessons.advance(p_step int, p_len int, p_player int) RETURNS int
LANGUAGE plpgsql IMMUTABLE SET search_path = pg_catalog, pg_temp AS $f$
DECLARE s int := p_step;
BEGIN
  WHILE s < p_len AND s % 2 <> p_player LOOP
    s := s + 1;
  END LOOP;
  RETURN s;
END $f$;
REVOKE ALL ON FUNCTION lessons.advance(int, int, int) FROM PUBLIC;

-- A row as the page reads it, `p_moves` the chapter's script: `played` is the plies on the board up to the row's step, no
-- ply after it (the page judges nothing and holds no ply it has not reached; what a hint buys is lesson_hint's token). `hints` is the
-- hints taken this attempt; `budget` (a budget course's only) is what the app's budget hook says is left.
-- The signature changed (a script instead of its length), so the old one is dropped.
DROP FUNCTION IF EXISTS lessons.view(public.lesson_progress, int);
DROP FUNCTION IF EXISTS lessons.view(public.lesson_progress, jsonb);
DROP FUNCTION IF EXISTS lessons.view(public.lesson_progress, jsonb, jsonb);
CREATE FUNCTION lessons.view(r public.lesson_progress, p_moves jsonb, p_budget jsonb) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path = pg_catalog, pg_temp AS $f$
  SELECT jsonb_build_object('course', r.course, 'chapter', r.chapter, 'part', r.part, 'step', r.step,
    'wrongs', r.wrongs, 'step_wrongs', r.step_wrongs, 'pool_said', r.pool_said, 'hinted', r.hinted, 'hints', r.hints,
    'done', r.done, 'over', r.step >= jsonb_array_length(p_moves),
    'played', coalesce((SELECT jsonb_agg(m.token ORDER BY m.i) FROM jsonb_array_elements(p_moves) WITH ORDINALITY AS m(token, i) WHERE m.i <= r.step), '[]'::jsonb))
    || CASE WHEN p_budget IS NULL THEN '{}'::jsonb ELSE jsonb_build_object('budget', p_budget) END
$f$;
REVOKE ALL ON FUNCTION lessons.view(public.lesson_progress, jsonb, jsonb) FROM PUBLIC;

-- One entry through the ledger: a row goes in first, and the app's hook is called only when it did, so an entry is
-- settled once whatever the hook does with a second call. A hook that raises (short of gold) takes the ledger row
-- with it: the same transaction. An entry of nothing is recorded and settled with no call.
DROP FUNCTION IF EXISTS lessons.settle(uuid, text, text, int);
CREATE FUNCTION lessons.settle(p_who uuid, p_entry text, p_kind text, p_amount int) RETURNS void
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $f$
DECLARE added int;
BEGIN
  INSERT INTO lessons.paid (owner, entry, kind, amount) VALUES (p_who, p_entry, p_kind, p_amount)
    ON CONFLICT (owner, entry) DO NOTHING RETURNING 1 INTO added;
  IF added IS NULL OR p_amount <= 0 THEN
    RETURN;
  END IF;
  IF p_kind IN ('open', 'hint') THEN
    PERFORM lessons_app.pay(p_who, p_entry, p_amount);
  ELSE
    PERFORM lessons_app.reward(p_who, p_entry, p_amount);
  END IF;
END $f$;
REVOKE ALL ON FUNCTION lessons.settle(uuid, text, text, int) FROM PUBLIC;

-- What the app's budget hook says is left, as an object: SQL NULL or anything but a json object is the hook's bug and is refused loudly (22000), never read
-- as unlimited; only an explicit `{}` is. Called under the row's lock (after any spend), so the answer is the one this call's own state gives.
DROP FUNCTION IF EXISTS lessons.budget_of(uuid, text);
CREATE FUNCTION lessons.budget_of(p_who uuid, p_course text) RETURNS jsonb
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $f$
DECLARE v jsonb := lessons_app.budget(p_who, p_course);
BEGIN
  IF v IS NULL OR jsonb_typeof(v) <> 'object' THEN
    RAISE EXCEPTION 'lessons: the budget hook must answer a json object (use {} for unlimited), not %', coalesce(jsonb_typeof(v), 'NULL') USING ERRCODE = 'data_exception';
  END IF;
  RETURN v;
END $f$;
REVOKE ALL ON FUNCTION lessons.budget_of(uuid, text) FROM PUBLIC;

-- A budget whose `lives` is a number at or below 0 refuses: 'lessons: no lives'.
DROP FUNCTION IF EXISTS lessons.need_lives(jsonb);
CREATE FUNCTION lessons.need_lives(p_budget jsonb) RETURNS void
LANGUAGE plpgsql IMMUTABLE SET search_path = pg_catalog, pg_temp AS $f$
BEGIN
  IF jsonb_typeof(p_budget -> 'lives') = 'number' AND (p_budget ->> 'lives')::numeric <= 0 THEN
    RAISE EXCEPTION 'lessons: no lives' USING ERRCODE = 'check_violation';
  END IF;
END $f$;
REVOKE ALL ON FUNCTION lessons.need_lives(jsonb) FROM PUBLIC;

-- The read-only gates, in their order, for the three functions: who, which chapter, whether it is on for them, and
-- whether their plan may open lessons. Returns {who, course, pi, ci, price} (the part's and the chapter's place,
-- from 0). Nothing is charged here, and the budget is not read: a budget course's is read by each function under its row's lock
-- (lessons.budget_of), since a read before the lock is stale by the time the lock is had.
DROP FUNCTION IF EXISTS lessons.gate(text, text);
DROP FUNCTION IF EXISTS lessons.gate(text, text, boolean);
CREATE FUNCTION lessons.gate(p_course text, p_chapter text) RETURNS jsonb
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $f$
DECLARE
  v_who uuid := public.auth_uid();
  v_claims jsonb := nullif(current_setting('request.jwt.claims', true), '')::jsonb;
  v_claim text := v_claims ->> 'guest';
  v_course jsonb;
  v_price int;
  v_pi int;
  v_ci int;
BEGIN
  IF v_who IS NULL THEN
    RAISE EXCEPTION 'lessons: a guest has no lessons' USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_course := CASE WHEN p_course IS NOT NULL AND char_length(p_course) <= 64 THEN lessons.spec() -> 'courses' -> p_course END;
  -- A guest is the fork's `guest` claim (read as text: anything but an explicit false counts, a claim that is no boolean or is null is a
  -- refusal too) or the upstream runtime's `acr` of "0". A course that says `guests` leaves them to the app's price hook; any other
  -- (an unknown one too) refuses them before anything else is read.
  IF (jsonb_exists(v_claims, 'guest') AND v_claim IS DISTINCT FROM 'false' OR v_claims ->> 'acr' = '0')
     AND NOT coalesce((v_course ->> 'guests')::boolean, false) THEN
    RAISE EXCEPTION 'lessons: a guest has no lessons' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_course IS NULL OR p_chapter IS NULL OR char_length(p_course) > 64 OR char_length(p_chapter) > 64 THEN
    RAISE EXCEPTION 'lessons: no such chapter' USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF v_course IS NULL THEN
    RAISE EXCEPTION 'lessons: no such chapter' USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF NOT coalesce(pronto_flags.flag_on_strict(v_course ->> 'flag', v_who), false) THEN
    RAISE EXCEPTION 'lessons: unavailable' USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_price := lessons_app.price(v_who, p_course);
  IF v_price IS NULL OR v_price < 0 THEN
    RAISE EXCEPTION 'lessons: not for this plan' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT p.i - 1, ch.j - 1 INTO v_pi, v_ci
    FROM jsonb_array_elements(v_course -> 'parts') WITH ORDINALITY AS p(part, i),
         jsonb_array_elements(p.part -> 'chapters') WITH ORDINALITY AS ch(chapter, j)
    WHERE ch.chapter ->> 'id' = p_chapter;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'lessons: no such chapter' USING ERRCODE = 'invalid_parameter_value';
  END IF;
  RETURN jsonb_build_object('who', v_who, 'course', v_course, 'pi', v_pi, 'ci', v_ci, 'price', v_price);
END $f$;
REVOKE ALL ON FUNCTION lessons.gate(text, text) FROM PUBLIC;

-- Open a chapter: a new row at the first ply the player moves, or a finished chapter played again (the counters and the
-- hint and the hints taken reset, `done` kept), or the row of one in progress as it is. A chapter after another's end is locked until
-- that is done. Charged last, once, at the tier's price.
DROP FUNCTION IF EXISTS public.lesson_start(text, text);
CREATE FUNCTION public.lesson_start(course text, chapter text) RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $f$
#variable_conflict use_variable
DECLARE
  g jsonb := lessons.gate(course, chapter);
  v_who uuid := (g ->> 'who')::uuid;
  v_pi int := (g ->> 'pi')::int;
  v_ci int := (g ->> 'ci')::int;
  v_part jsonb := g -> 'course' -> 'parts' -> v_pi;
  v_ch jsonb := v_part -> 'chapters' -> v_ci;
  v_n int := jsonb_array_length(v_ch -> 'moves');
  v_player int := (v_part ->> 'player')::int;
  v_id text := v_who::text || '/' || course || '/' || chapter;
  v_need jsonb;
  v_first int;
  v_new boolean;
  v_budget jsonb;
  r public.lesson_progress;
BEGIN
  -- A budget course: the account's budget is one across its parts and courses, so its reads and spends are serialized by one advisory lock, taken
  -- before the first progress-row lock in lesson_start, lesson_move and lesson_hint alike (one order, no deadlock).
  IF coalesce((g -> 'course' ->> 'budget')::boolean, false) THEN
    PERFORM pg_advisory_xact_lock(hashtextextended('lessons/budget/' || v_who::text, 0));
  END IF;
  -- Locked: the chapter before it in its part, or, for a part's first, every chapter of the part before.
  IF v_ci > 0 THEN
    v_need := jsonb_build_array(v_part -> 'chapters' -> (v_ci - 1));
  ELSIF v_pi > 0 THEN
    v_need := g -> 'course' -> 'parts' -> (v_pi - 1) -> 'chapters';
  END IF;
  IF v_need IS NOT NULL AND EXISTS (
    SELECT 1 FROM jsonb_array_elements(v_need) AS n
    WHERE NOT EXISTS (
      SELECT 1 FROM public.lesson_progress lp
      WHERE lp.owner_id = v_who AND lp.id = v_who::text || '/' || course || '/' || (n ->> 'id') AND lp.done)
  ) THEN
    RAISE EXCEPTION 'lessons: locked' USING ERRCODE = 'check_violation';
  END IF;

  v_first := lessons.advance((v_ch ->> 'shown')::int, v_n, v_player);
  INSERT INTO public.lesson_progress (id, course, chapter, part, step, wrongs, step_wrongs, pool_said, hinted, done, updated, owner_id)
    VALUES (v_id, course, chapter, v_part ->> 'id', v_first, 0, 0, 0, -1, false, now(), v_who)
    ON CONFLICT (id) DO NOTHING;
  v_new := FOUND;
  SELECT * INTO r FROM public.lesson_progress lp WHERE lp.id = v_id AND lp.owner_id = v_who FOR UPDATE;
  -- A budget course: the lives are read under the row's lock, so a move that spent the last one is seen (a raise undoes the row made above).
  IF coalesce((g -> 'course' ->> 'budget')::boolean, false) THEN
    v_budget := lessons.budget_of(v_who, course);
    PERFORM lessons.need_lives(v_budget);
  END IF;
  IF NOT v_new AND r.step >= v_n THEN
    UPDATE public.lesson_progress lp
      SET step = v_first, wrongs = 0, step_wrongs = 0, pool_said = 0, hinted = -1, hints = 0, step_attempts = '{}', updated = now()
      WHERE lp.id = v_id
      RETURNING * INTO r;
  END IF;
  PERFORM lessons.settle(v_who, 'lesson/' || course || '/' || chapter || '/open', 'open', (g ->> 'price')::int);
  RETURN lessons.view(r, v_ch -> 'moves', v_budget)::json;
END $f$;
REVOKE ALL ON FUNCTION public.lesson_start(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.lesson_start(text, text) TO app_user;

-- A move at `step`: judged by the token's equality with the script's (or a step's `also`); the row carries `verdict`, 'right', 'wrong' or 'stale', which is the
-- page's only grade. A move at any other step, after the end, or past a
-- script since shortened, is a retry or a stale page and changes nothing: the row is returned for the page to adopt.
-- `attempt` (PRONTO-2950) is the page's id for the move it plays: the row keeps every wrong one judged at the ply (all of them, at most 256), and the same id again at the same step (the answer was
-- lost and the page sent it again) returns the row as it stands, verdict 'wrong', without judging or spending again; a new id is a new guess. No id
-- (NULL) is no such protection. A budget course's lives and hints are read under the row's lock; a refusal for no lives comes before 'stale'.
DROP FUNCTION IF EXISTS public.lesson_move(text, text, int, text);
DROP FUNCTION IF EXISTS public.lesson_move(text, text, int, text, text);
CREATE FUNCTION public.lesson_move(course text, chapter text, step int, token text, attempt text DEFAULT NULL) RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $f$
#variable_conflict use_variable
DECLARE
  g jsonb := lessons.gate(course, chapter);
  v_who uuid := (g ->> 'who')::uuid;
  v_part jsonb := g -> 'course' -> 'parts' -> (g ->> 'pi')::int;
  v_ch jsonb := v_part -> 'chapters' -> (g ->> 'ci')::int;
  v_moves jsonb := v_ch -> 'moves';
  v_n int := jsonb_array_length(v_moves);
  v_player int := (v_part ->> 'player')::int;
  v_id text := v_who::text || '/' || course || '/' || chapter;
  v_step int := step;
  v_next int;
  v_was_done boolean;
  v_own int;
  v_verdict text := 'wrong';
  v_budget jsonb;
  r public.lesson_progress;
BEGIN
  IF token IS NULL OR char_length(token) > 64 OR char_length(attempt) > 64 OR v_step IS NULL OR v_step < 0 THEN
    RAISE EXCEPTION 'lessons: bad move' USING ERRCODE = 'invalid_parameter_value';
  END IF;
  -- A budget course: the account's budget is one across its parts and courses, so its reads and spends are serialized by one advisory lock, taken
  -- before the first progress-row lock in lesson_start, lesson_move and lesson_hint alike (one order, no deadlock).
  IF coalesce((g -> 'course' ->> 'budget')::boolean, false) THEN
    PERFORM pg_advisory_xact_lock(hashtextextended('lessons/budget/' || v_who::text, 0));
  END IF;
  -- The part's rows of the account, in id order, before this one: two moves finishing the part's last two chapters at
  -- once meet here, and the second sees the first's chapter done (so the bonus is paid by one of them, and no two
  -- moves wait on each other's rows).
  PERFORM 1 FROM public.lesson_progress lp
    WHERE lp.owner_id = v_who AND lp.course = course AND lp.part = v_part ->> 'id' ORDER BY lp.id FOR UPDATE;
  SELECT * INTO r FROM public.lesson_progress lp WHERE lp.id = v_id AND lp.owner_id = v_who FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'lessons: not started' USING ERRCODE = 'check_violation';
  END IF;
  IF coalesce((g -> 'course' ->> 'budget')::boolean, false) THEN
    v_budget := lessons.budget_of(v_who, course);
  END IF;
  -- The same attempt again: a wrong move already judged (a right one moved the step), told back as it was.
  IF attempt IS NOT NULL AND attempt = ANY (r.step_attempts) AND v_step = r.step AND r.step < v_n THEN
    RETURN (lessons.view(r, v_moves, v_budget) || jsonb_build_object('verdict', 'wrong'))::json;
  END IF;
  IF v_budget IS NOT NULL THEN
    PERFORM lessons.need_lives(v_budget);
  END IF;
  IF v_step <> r.step OR r.step >= v_n THEN
    RETURN (lessons.view(r, v_moves, v_budget) || jsonb_build_object('verdict', 'stale'))::json;
  END IF;

  -- Right: the script's token, or one the ply's `also` lists (the script goes on as written).
  IF token = v_moves ->> v_step OR jsonb_exists(coalesce(v_ch -> 'also' -> v_step::text, '[]'::jsonb), token) THEN
    v_verdict := 'right';
    v_next := lessons.advance(v_step + 1, v_n, v_player);
    v_was_done := r.done;
    UPDATE public.lesson_progress lp
      SET step = v_next, step_wrongs = 0, done = lp.done OR v_next >= v_n, step_attempts = '{}', updated = now()
      WHERE lp.id = v_id
      RETURNING * INTO r;
    IF v_next >= v_n AND NOT v_was_done THEN
      PERFORM lessons.settle(v_who, 'lesson/' || course || '/' || chapter || '/done', 'done', (v_part ->> 'reward')::int);
      -- The part's last chapter: its bonus.
      IF NOT EXISTS (
        SELECT 1 FROM jsonb_array_elements(v_part -> 'chapters') AS pc
        WHERE NOT EXISTS (
          SELECT 1 FROM public.lesson_progress lp
          WHERE lp.owner_id = v_who AND lp.id = v_who::text || '/' || course || '/' || (pc ->> 'id') AND lp.done)
      ) THEN
        PERFORM lessons.settle(v_who, 'lesson/' || course || '/' || (v_part ->> 'id') || '/bonus', 'bonus', (v_part ->> 'bonus')::int);
      END IF;
    END IF;
  ELSE
    -- Every id at the ply is kept until it advances, so none is dropped and counted again on its retry: past 256 a new wrong guess is
    -- refused instead (a right move never is: it empties the list).
    IF attempt IS NOT NULL AND cardinality(r.step_attempts) >= 256 THEN
      RAISE EXCEPTION 'lessons: too many guesses' USING ERRCODE = 'check_violation';
    END IF;
    -- The page's own count (lessons.js pick): a wrong move past the ply's own lines says one of the part's pool.
    -- A budget course: the app spends a life first, and a raise (no lives left) takes the move with it. What is left is read again after.
    IF v_budget IS NOT NULL THEN
      PERFORM lessons_app.spend(v_who, course, 'life', 'lesson/' || course || '/' || chapter || '/' || v_step);
      v_budget := lessons.budget_of(v_who, course);
    END IF;
    v_own := coalesce((v_ch -> 'own' ->> v_step::text)::int, 0);
    UPDATE public.lesson_progress lp
      SET wrongs = lp.wrongs + 1, step_wrongs = lp.step_wrongs + 1,
          pool_said = lp.pool_said + CASE WHEN lp.step_wrongs + 1 > v_own THEN 1 ELSE 0 END,
          step_attempts = CASE WHEN attempt IS NULL THEN lp.step_attempts
            ELSE array_append(lp.step_attempts, attempt) END,
          updated = now()
      WHERE lp.id = v_id
      RETURNING * INTO r;
  END IF;
  RETURN (lessons.view(r, v_moves, v_budget) || jsonb_build_object('verdict', v_verdict))::json;
END $f$;
REVOKE ALL ON FUNCTION public.lesson_move(text, text, int, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.lesson_move(text, text, int, text, text) TO app_user;

-- A hint at the step the lesson is at: its token, charged once an entry (a hint bought stays bought, a replay
-- included; a budget course's is spent and counted once a move, a repeat at the move free). A stale step or a finished chapter changes nothing and costs nothing.
DROP FUNCTION IF EXISTS public.lesson_hint(text, text, int);
CREATE FUNCTION public.lesson_hint(course text, chapter text, step int) RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $f$
#variable_conflict use_variable
DECLARE
  g jsonb := lessons.gate(course, chapter);
  v_who uuid := (g ->> 'who')::uuid;
  v_moves jsonb := g -> 'course' -> 'parts' -> (g ->> 'pi')::int -> 'chapters' -> (g ->> 'ci')::int -> 'moves';
  v_n int := jsonb_array_length(v_moves);
  v_id text := v_who::text || '/' || course || '/' || chapter;
  v_step int := step;
  v_budget jsonb;
  v_new boolean := false;
  r public.lesson_progress;
BEGIN
  IF v_step IS NULL OR v_step < 0 THEN
    RAISE EXCEPTION 'lessons: bad step' USING ERRCODE = 'invalid_parameter_value';
  END IF;
  -- A budget course: the account's budget is one across its parts and courses, so its reads and spends are serialized by one advisory lock, taken
  -- before the first progress-row lock in lesson_start, lesson_move and lesson_hint alike (one order, no deadlock).
  IF coalesce((g -> 'course' ->> 'budget')::boolean, false) THEN
    PERFORM pg_advisory_xact_lock(hashtextextended('lessons/budget/' || v_who::text, 0));
  END IF;
  SELECT * INTO r FROM public.lesson_progress lp WHERE lp.id = v_id AND lp.owner_id = v_who FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'lessons: not started' USING ERRCODE = 'check_violation';
  END IF;
  -- Read under the row's lock, so a request that waited for another's spend answers what is left after it, a repeat at the move included.
  IF coalesce((g -> 'course' ->> 'budget')::boolean, false) THEN
    v_budget := lessons.budget_of(v_who, course);
  END IF;
  IF v_step <> r.step OR r.step >= v_n THEN
    RETURN lessons.view(r, v_moves, v_budget)::json;
  END IF;
  -- A budget course: a hint at a move not yet hinted this attempt is spent and counted once; the same move again is free.
  IF v_budget IS NOT NULL AND r.hinted <> v_step THEN
    PERFORM lessons_app.spend(v_who, course, 'hint', 'lesson/' || course || '/' || chapter || '/' || v_step);
    v_budget := lessons.budget_of(v_who, course);
    v_new := true;
  END IF;
  PERFORM lessons.settle(v_who, 'lesson/' || course || '/' || chapter || '/' || v_step, 'hint', (g -> 'course' -> 'hint' ->> 'price')::int);
  UPDATE public.lesson_progress lp SET hinted = v_step, hints = lp.hints + CASE WHEN v_new THEN 1 ELSE 0 END, updated = now() WHERE lp.id = v_id RETURNING * INTO r;
  RETURN (lessons.view(r, v_moves, v_budget) || jsonb_build_object('token', v_moves ->> v_step))::json;
END $f$;
REVOKE ALL ON FUNCTION public.lesson_hint(text, text, int) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.lesson_hint(text, text, int) TO app_user;

NOTIFY pgrst, 'reload schema';
