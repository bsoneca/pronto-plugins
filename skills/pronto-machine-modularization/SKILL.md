---
name: pronto-machine-modularization
description: "Make a pronto app's state machines independent: each writes only its own tables and reacts to declared events, its trigger SQL is its own file, and its unit cases rerun alone. Use when a change to one machine reruns every machine's cases, when machines write each other's tables, or when the user asks to modularize, decouple or split state machines. To split the CUE design itself, use pronto-modular-design."
---

# pronto-machine-modularization

A machine is independent when a change to it cannot change what another machine does, and reruns only its own cases.
Three things break that, in this order of cost to fix: cases that read the whole app, one database file holding every
machine, and machines writing each other's tables.

## Measure first

Run `./saytw test` twice unchanged, then once after a one-line edit to one machine. Record wall time, CPU-s and, for each
suite, whether it ran or was reported cached. A suite reruns because something it read changed: find that file before
designing anything.

Then map, for each machine: the tables it writes, the SQL files it calls, and the cases that fire it. Reading the SQL
misses calls made through helpers and fixtures, so measure which triggers fire: run the cases once with
`track_functions = 'all'` and read `pg_stat_user_functions` per case.

Stop if the cases that could be skipped are few. Every suite loads its own database, so more suites cost more on a full
run. Set a limit on that overhead before building (seconds added to `UNIT_ALL=1 test`) and hold each split to it.

## 1. Move whole-app cases out of the database suites

A case that evaluates the spec, scans message catalogues or reads generated facts makes its whole suite rerun on edits
that touch no SQL. Move such cases to their own suite, and add a case asserting that the database suites read no spec or
message file. This needs no change to any machine, so do it first.

## 2. One SQL file per machine

Have `generate` also write each machine's trigger SQL to its own file, beside the migration the database applies. Add a
case that the slices joined are byte-identical to that migration, and derive the list of files from the generator, never
by hand. On its own this changes no timing: it is what lets a suite's inputs be one machine's SQL.

## 3. Stop machines writing each other's tables

- **Ownership in CUE.** Declare which machine owns each table. Machines sharing a table are one owner.
- **A guard.** A case fails when a machine's function writes a table it does not own, with a list of known exceptions
  that only shrinks. Land it before the first fix.
- **Events.** A write into another owner's table becomes a row in one events entity, inserted in the same transaction,
  which the owner's trigger consumes. Same end states, same timing, same audit trail.
- **Keep the event kind out of the model.** Store it as a plain string that the emitting function checks against the
  declared kinds. A database constraint listing the kinds adds a migration to every new event, and parallel changes
  collide on it.
- **One pull request per coupling,** smallest first. Every existing case passes unchanged, a new case shows the event
  reaching its owner, and migrations only add. A function whose signature changes is dropped before it is created.

If a coupling cannot be moved without changing behaviour, stop and ask.

## 4. Group the suites

Do this last: steps 2 and 3 decide what the groups are. One suite per independent machine or group, each loading
only the SQL it needs, plus one for the flows that cross them. Balance them, since the slowest suite sets the wall
time. Then repeat the measurement and compare with your limit: a split that only adds databases makes the gate slower.

## Every change

- `generate` leaves a clean tree, `lint` and `UNIT_ALL=1 test` pass, and `integrate@local` passes.
- The total number of cases does not drop. Count them per suite, before and after.
- `tests/unit.ts`, `tests/unit/select.js` and `tests/unit/schema.cue` are the same in every app: change all of them
  together or none.
- Report wall time and CPU-s for the unchanged run and the one-machine edit, before and after.
