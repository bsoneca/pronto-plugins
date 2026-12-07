// Upstream's store as the flags shim meets it, in SQL, for the tests that run it (sql_test.ts on PGlite, test/fake_pg.ts behind
// live_test.nu's fake database): the roles it needs, an evaluator stand-in (PGlite cannot load upstream's PL/V8 one), the
// same names, columns and grants as upstream's store.sql, and what store.sql needs of mecha.

export const ROLES = `DO $r$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'app_user') THEN CREATE ROLE app_user; END IF;
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'anon') THEN CREATE ROLE anon; END IF;
END $r$;`;

// The evaluator stand-in. A hook: a test that wants to know it was not asked sets pronto_flags.evaluate_trace.
export const EVALUATE = `
CREATE OR REPLACE FUNCTION pronto_flags.evaluate(doc jsonb, key text, subject text) RETURNS jsonb LANGUAGE plpgsql AS $e$
DECLARE f jsonb := doc -> 'flags' -> key; v text; t jsonb; r text;
BEGIN
  IF f IS NULL THEN RAISE EXCEPTION 'FLAG_NOT_FOUND: %', key; END IF;
  IF current_setting('pronto_flags.evaluate_forbidden', true) = 'on' THEN RAISE EXCEPTION 'the evaluator was asked about %', key; END IF;
  v := f ->> 'defaultVariant'; t := f -> 'targeting';
  IF subject IS NOT NULL AND t IS NOT NULL AND t <> '{}'::jsonb AND coalesce(f ->> 'state', 'ENABLED') = 'ENABLED' THEN
    IF t #> '{if,0,in,0,var}' <> '"targetingKey"'::jsonb OR t -> 'if' -> 1 IS NULL THEN RAISE EXCEPTION 'stand-in evaluator: unsupported targeting %', t; END IF;
    IF (t #> '{if,0,in,1}') @> to_jsonb(subject) THEN r := t #>> '{if,1}'; END IF;
    IF r IS NOT NULL AND f -> 'variants' ? r THEN v := r; END IF;
  END IF;
  RETURN jsonb_build_object('value', f -> 'variants' -> v, 'variant', v);
END $e$;
REVOKE ALL ON FUNCTION pronto_flags.evaluate(jsonb, text, text) FROM PUBLIC;
`;

// Upstream's store as the shim meets it, written for this test: the same names, columns and grants as store.sql's.
export const STANDIN = `
CREATE SCHEMA IF NOT EXISTS pronto_flags;
GRANT USAGE ON SCHEMA pronto_flags TO PUBLIC;
CREATE TABLE IF NOT EXISTS pronto_flags.definitions (
  key text PRIMARY KEY, definition jsonb NOT NULL, evaluators jsonb NOT NULL, deployment_default text NOT NULL,
  override_variant text, value_overrides jsonb NOT NULL DEFAULT '{}', removed_in text, changed_at timestamptz NOT NULL DEFAULT now());
CREATE OR REPLACE FUNCTION pronto_flags.effective(d pronto_flags.definitions) RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path = pg_catalog AS $s$
  SELECT d.definition || jsonb_build_object('variants', (d.definition -> 'variants') || d.value_overrides, 'defaultVariant', coalesce(d.override_variant, d.deployment_default))
$s$;
CREATE OR REPLACE FUNCTION pronto_flags.seed(release_id text, document jsonb, defaults jsonb) RETURNS void LANGUAGE sql AS $s$
  INSERT INTO pronto_flags.definitions (key, definition, evaluators, deployment_default)
    SELECT key, value, '{}'::jsonb, defaults ->> key FROM jsonb_each(document -> 'flags')
  ON CONFLICT (key) DO UPDATE SET definition = excluded.definition, deployment_default = excluded.deployment_default
$s$;
REVOKE ALL ON FUNCTION pronto_flags.seed(text, jsonb, jsonb) FROM PUBLIC;
CREATE OR REPLACE FUNCTION pronto_flags.resolved(key text, subject text) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog AS $s$
DECLARE doc jsonb;
BEGIN
  SELECT jsonb_build_object('flags', jsonb_build_object(d.key, pronto_flags.effective(d)), '$evaluators', d.evaluators) INTO doc FROM pronto_flags.definitions d WHERE d.key = resolved.key;
  IF NOT FOUND THEN RAISE EXCEPTION 'FLAG_NOT_FOUND: %', key; END IF;
  RETURN pronto_flags.evaluate(doc, key, subject);
END $s$;
REVOKE ALL ON FUNCTION pronto_flags.resolved(text, text) FROM PUBLIC;
`;

// What store.sql needs of mecha, as stubs: its exemption table, its row-level-security procedure.
export const MECHA_STUBS = `
CREATE SCHEMA IF NOT EXISTS mecha;
CREATE TABLE IF NOT EXISTS mecha.rls_exempt (tbl text PRIMARY KEY, reason text);
CREATE OR REPLACE PROCEDURE public.rls_protect(t regclass) LANGUAGE sql AS 'SELECT 1';
`;

