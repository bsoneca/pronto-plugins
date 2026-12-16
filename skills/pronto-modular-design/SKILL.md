---
name: pronto-modular-design
description: "Splits expensive Pronto CUE designs into modules and groups release integration tests by state machine. Use for a new modular app, a slow spec export, or a release suite that reruns unrelated machines."
---

# pronto-modular-design

A plugin beside pronto, not part of it: the app holds the modules, the plugin writes what every modular app shares (the build
step, the lint, the generate rule, the `#Modules` schema).

For release tests, go straight to “Release tests by state machine”. A slow release suite alone is no reason to split the app's spec.

## When to use it, and how to measure first

Only when the design's own export is the cost. Measure before touching anything, through the machine's budget:

```sh
deno run -A tests/slot.ts --weight 6 --what "spec build" -- /usr/bin/time -l <the export generate runs>
```

Run `CUE_EXPORTED=off` for a full build, then the same again (unchanged), then after an edit to one family of data. Report CPU-s
(user+sys) and the peak resident set. Run each export `generate` makes separately, too: the cost is often not the one you think.

- aprende: the spec was 8 evaluations of the whole spec, about 20 CPU-s and 9 GB each, and an edit to one lesson re-ran all of them.
  Split: an edit is one module and a join, about 12 CPU-s and 1.2 GB.
- Bonk Chess: the spec export is 0.45 CPU-s and 158 MB. The 9 CPU-s and 3.5 GB are `cue export .`, the app's root package, which does
  not read `spec/`. Splitting the spec would have saved nothing: it was not split. Find what is evaluated before splitting it.

If the spec alone costs a few CPU-seconds and well under a GB, stop and say so.

## Start a new modular app

From a pronto app whose four verbs are green:

```sh
${CLAUDE_PLUGIN_ROOT}/bin/pronto-modular-design .
./saytw --script tools.nu cue cmd generate ./pronto
./saytw generate && ./saytw lint && ./saytw test
```

It writes the generate rule, the build step (`modules/build.nu`), the lint (`modules/lint.ts`) and `#Modules`, and seeds, once, a
`modules/modules.cue`, a schema module, an example module and a `join/` package, which `generate` runs end to end. Replace the
example with the app's families: one module per family of data that changes together (a subject, an exam edition, a level pack).
Rerunning it changes only what is missing or regenerated; the app's own files are kept.

## Split an existing app, family by family

1. Map the families and what each reads of the others (grep the data's references). Shared definitions go in the schema; shared
   data (a list every family checks against) is its own module, read through its export.
2. Keep the output byte-identical, and diff it after every step: the file the readers read (`spec.json` in aprende), compared to
   main's after merging main. Never drop a check or slim a value; a check that spans families moves to the join.
3. One family at a time: move its files to `modules/<name>/` (package `<name>`), list it in `modules/modules.cue` (`needs`, `expr`,
   `join`, `owns`), and leave a one-line stub in the old file name in the join package that reads the module's export, so the join's
   field order stays what it was (a struct read from JSON can reorder fields).
4. A module checks its own data and exports it finished: its schema defaults and derived fields applied, its checks as hidden fields
   inside `out`. The join embeds the exports and merges their disjoint subtrees, and does not evaluate the schema over them again.

## The rules

- **Schema**: a module imports only the schema module as CUE; any other module only through its export. `modules/lint.ts` fails the
  test otherwise, and for overlapping `owns` and a `needs` cycle.
- **`deps/` embed**: `build.nu` writes each export beside every module that needs it, `modules/<m>/deps/<dep>.json`, and the module
  embeds it with `@embed(file="deps/<dep>.json")` (needs `@extern(embed)` at the top of the file). Both `deps/` and the join's
  output are ignored, never committed.
- **Join**: embeds the exports (`join` paths) and keeps only the checks that span modules (ids unique across everything, no repeats,
  derived walks). Its stubs keep the field order of the original files.

## Tests in chunks

A module names the unit suites that check its data (`tests`, the names `tests/unit/suites.cue`'s `#Suite` lists), and `app: #App &
{tests: [...]}` at the top of `modules/modules.cue` names the suites no module owns (the harness's, the app's wiring). `app` is
what turns the chunks on; with neither, the app is linted and built as before. Then `modules/build.nu` writes
`modules/chunks.json` and `modules/lint.ts` fails when a suite is in no chunk, in two chunks, in a chunk that does not list it, or
when no check of `test` runs `tests/unit.ts -- <suite>` (`.bayt/checks.yaml`). `app` names that chunk, never a module.

## Reads, shared files and what chunks.json holds

A module's `reads` lists the modules whose exports it reads (beyond `needs`): a change to one of them re-selects it. Each chunk selects on its own `reads` alone; `app.reads` joins the app chunk's reach only. `app` takes the
same `reads` (the modules whose exports the suites and the app read) and `shared`, the app-relative files every chunk reads (the app's
shared files). `reads` entries must name listed modules. `modules/build.nu` writes, after `suites` and `chunks`, `exports` (the
sha256 of each exported module's bytes), `modules` (each module's sorted `needs` and `reads`), `app` (its sorted `reads` and
`shared`) and `sql` (each table, view or function a module's export creates with `CREATE`, by name without its schema, to the first
module that creates it), all sorted, so the same inputs give the same bytes. Once modules.cue has an `app`, every scenario
(`tests/scenarios/*.cue` but `schema.cue`) declares `module: "<chunk>"`, a module's name or `app`, and `modules/lint.ts` refuses one that does not.

## Release tests by state machine

Time the full release test command and inventory both the cases it defines and the ones it actually calls. Resolve missing or duplicate cases before using the inventory as a baseline.

Group cases in CUE by the release state they exercise. For example, lease acquisition belongs to the lease group. Losing a lease during rollback belongs to a cross-machine group that depends on both. Keep release cases out of the app's unit `tests` list. Follow the [release group contract](../../modular-design/README.md#release-tests-by-state-machine).

Run each group in isolation, then compare the combined case names and outcomes with a full run. Verify a single-machine edit, a shared input change and an unknown input. Report elapsed time and predicted savings separately while shadow mode still runs every group.

## Pitfalls

- **Hidden fields are package-scoped.** A check another package must read (`_ids`, `_habilidades`) becomes a definition field
  (`#ids`) in the schema; the old package aliases it back (`#Trilha: T={schema.#Trilha, _ids: T.#ids}`; an embedding does not bring
  its labels into scope, a `T=` alias does).
- **A definition that reads ambient data takes it as a parameter**: `#Cabe` reads the skills map, so it takes `#hab` (the one skill),
  and the package that owns the data binds it (`#Cabe: schema.#Cabe & {codigo: _, #hab: skills[codigo]}`). Pass the one entry, not
  the whole map: unifying a big map per use costs more than the split saves. Do not write `let h = #hab` and use `h` in another
  `let`: it hid conflicts from `cue vet`; inline `#hab`.
- **No parent-folder embed.** cue 0.16 refuses `@embed(file="../x/out.json")`, hence `deps/` and the join's own folder.
- **A pattern-closed definition is closed.** A struct that used to be an open pattern (`trilhasExame: [#Fonte]: {...}`) becomes
  a definition that rejects extra fields: add `...`.
- **Exports are gitignored build output.** A fresh checkout has none, so whatever evaluates the join first (the package's own
  generate step, another app that imports the spec: aprende-professor's catalogue) runs `modules/build.nu` first.
- **`generate` runs the build before pronto's writer**, which evaluates the program that reads the exports. An app whose own step
  writes module files first (an importer) calls `modules/build.nu` itself after it.
- **A tool that copies the spec** (a designer's vetting copy) needs the module's own files as data of the join's package, and the
  schema linked: see aprende's `designer/copia.ts`.
