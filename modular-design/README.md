# modular-design

An app's design split into modules: small CUE packages, each evaluated and exported on its own, so a change re-evaluates the
module it touches and the step that joins them, never the whole design. It pays only when the design's own `cue export` is the
cost: measure first ([`pronto-modular-design` skill](../skills/pronto-modular-design/SKILL.md)).

## What a module is

- A CUE package in the app's `modules/<name>/`, with its own files only.
- It imports the app's **schema** module (`modules/schema`: the shared definitions) as CUE: definitions do not survive an export,
  and a schema is cheap to evaluate.
- It reads any other module's **export**, not its CUE: `modules/build.nu` copies each export a module needs into the module's own
  (ignored) `deps/` and the module embeds it, `@embed(file="deps/<dep>.json")` (cue 0.16 refuses an embed of a parent folder). An
  importer never re-evaluates its dependency, and the cue wrapper's key changes only when that export changes, not when its
  sources are reworded.
- It owns a disjoint subtree of the app's data, declared in `modules/modules.cue`. Two modules never write the same field.
- Its checks are hidden fields of what it exports (`out`), so exporting it is vetting it.

## Use

From a pronto app (a `program.cue`, a `cue.mod`):

```sh
<this repo>/bin/pronto-modular-design . 
./saytw --script tools.nu cue cmd generate ./pronto   # the seat: the generate rule
./saytw generate && ./saytw lint && ./saytw test
```

| Path in the app | Owner |
| --- | --- |
| `pronto/modular_design.cue` | regenerated: the `generate` rule (`nu modules/build.nu`), before pronto's writer, since the writer evaluates a program that reads the exports |
| `modular_design_plugin.cue` | regenerated: the schema (`#ModularDesign`, its `test` check), in the program's package |
| `modules/modules_plugin.cue` | regenerated: `#Modules`, in package `modules` |
| `modules/build.nu` | regenerated: the build step, each module exported in `needs` order, independent ones side by side |
| `modules/lint.ts` | regenerated: the lint |
| `modular_design_spec.cue` | seeded, then the app's: opts the lint into the program's checks |
| `modules/modules.cue`, `modules/schema/`, `modules/example/`, `join/` | seeded once, in an app with no `modules/modules.cue`: the app's own from then on |
| `.gitignore` | each module's `deps/` and each place an export is written for the join, added when missing |

`modules/modules.cue` lists the modules, held by `#Modules`: `needs` (the modules whose exports it reads), `expr` (what of the
package is its export), `join` (where the export is also written, for the package that joins the modules), `owns` (dotted
paths of the data it writes, a segment `*`, `a|b` or `1-9`) and `tests` (the unit suites that check it).

The **join** is a package of the app's that embeds the exports and merges their disjoint subtrees. It checks only what spans
modules; each module has already checked its own data.

## The lint

`modules/lint.ts` runs in `test` and fails when a module imports another module's CUE (the schema excepted), when two modules own
overlapping paths, when `needs` has a cycle or names a module that is not listed, when a folder under `modules/` is not listed, and
over the unit suites (below) once an app chunks them.

## Tests in chunks

A module names the unit suites that check its data (`tests`: the names `tests/unit/suites.cue`'s `#Suite` lists), and `app` names
the suites no module owns — the harness's, the app's wiring:

```cue
modules: #Modules & {
	example: {needs: ["schema"], owns: ["items.example"], tests: ["lessons"]}
}

app: #App & {tests: ["harness"]}
```

`app` is what turns the chunks on: an app with no `app` and no module `tests` is linted and built as before. Then
`modules/build.nu` writes `modules/chunks.json` (the suites, and each chunk's suites) and `modules/lint.ts` holds every suite to
exactly one chunk, run by a check of the app's `test` (`tests/unit.ts -- <suite>` in `.bayt/checks.yaml`). `app` is the name of
that chunk, never of a module.

## Reads, shared files and what chunks.json holds

A module's `reads` lists the modules whose exports it reads (beyond `needs`): a change to one of them re-selects it. Each chunk selects on its own `reads` alone; `app.reads` joins the app chunk's reach only. `app` takes the
same `reads` (the modules whose exports the suites and the app read) and `shared`, the app-relative files every chunk reads (the app's
shared files). `reads` entries must name listed modules. `modules/build.nu` writes, after `suites` and `chunks`, `exports` (the
sha256 of each exported module's bytes), `modules` (each module's sorted `needs` and `reads`), `app` (its sorted `reads` and
`shared`) and `sql` (each table, view or function a module's export creates with `CREATE`, by name without its schema, to the first
module that creates it), all sorted, so the same inputs give the same bytes. Once modules.cue has an `app`, every scenario
(`tests/scenarios/*.cue` but `schema.cue`) declares `module: "<chunk>"`, a module's name or `app`, and `modules/lint.ts` refuses one that does not.

## Release tests by state machine

Release integration tests use the same ownership rule as unit chunks, but the release engine owns their grouping. For example, [the node suite](../node/engine/release_test.nu) runs release code against simulated infrastructure. A change to the lease lifecycle can affect rollback even when no app module changes.

Each node group sources its own case file. Nushell's `view files` records the modules and shared helpers it loads. The inventory names data read by subprocesses. For example, the tunnel tests load `tunnel.nu` and `scratch.nu`, while the integration flows load `release.nu` and its imports. CI still forces a full run for shared or engine changes.

Use this contract when splitting a release suite:

- Declare each case once in CUE under the machine whose transition it checks. Give a flow spanning machines one owner and record all the machines it reads. A lease change selects both lease cases and flows that depend on leases.
- Derive the group runs and the full run from the same inventory. Check it against the test definitions independently. Fail validation on missing, unknown or duplicate cases. Each group starts with fresh fixtures and must pass without relying on another group's side effects.
- Include the case code, fixtures, machine dependencies and shared inputs in each group's fingerprint. A shared helper, workflow, tool or runtime pin change invalidates every group that uses it. If the affected groups cannot be determined, run the full suite. Keep required setup, installs and links outside cached results.
- Compare shadow predictions with actual outcomes before allowing reuse. A predicted hit never replaces a mandatory run. Keep the full release rehearsal intact, including checks that need live infrastructure.

## Tests

- [`tests.cue`](tests.cue): what the host writes, checked with `cue vet`.
- [`test.nu`](test.nu): the installer, the build step and the lint against a fresh example app, including an overlap, a
  cross-module import, a cycle and a suite out of its chunk that the lint refuses.

```sh
./saytw --script tools.nu cue vet -c ./modular-design
./saytw --script tools.nu cue vet -c -t package=check -t module=check ./modular-design/export
./saytw --script tools.nu nu modular-design/test.nu
```

## Measured (2026-11-08, BRT)

Through `tests/slot.ts --weight 6` with `/usr/bin/time -l`; CPU-s is user+sys.

**aprende**, fully split (bsoneca/pronto#877): schema, bncc, six subjects, rumo, seven exam
editions and two exams, `spec.json` byte-identical to before. The join merges the exports'
disjoint subtrees and runs only the checks that span modules, never `#Trilha` or `#Aula` again.

| case | before | after |
| --- | --- | --- |
| full build, cache off | 199.7 s, 8.9 GB | 33.8 s, 2.0 GB |
| one ma lesson | 167.3 s, 8.9 GB | 12.1 s, 1.2 GB |
| one lp lesson | 196.5 s, 8.5 GB | 12.5 s, 1.2 GB |
| one ENEM 2021 question | 45.9 s, 8.7 GB | 30.0 s, 1.9 GB |
| unchanged | 1.7 s, 0.37 GB | 26.3 s, 1.3 GB; 3.6 s, 0.47 GB since PRONTO-11 |

The unchanged case was worse at first: the cue wrapper replayed only claimed exports (learned peak
≥ 1 GB), and most modules are under that, so each was evaluated again. Since PRONTO-11
(bsoneca/pronto#1155) it replays every export that took more CPU than a hit costs: measured again on
2026-11-11 (BRT), the unchanged build is 3.6 CPU-s and 0.47 GB, against 11.5 CPU-s with the old
wrapper on the same tree. What is left is about 0.11 CPU-s per module's hit, one deno start each.

**Bonk Chess**, not split: its `spec/` exports in 0.45 CPU-s and 158 MB. Its generate's cost,
~9 CPU-s and 3.5 GB, is `cue export . -e analytics.out` over the app's root package, which a
`spec/` split would not touch. A design is split only where its own evaluation is the cost.
