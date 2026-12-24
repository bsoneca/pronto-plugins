# Pronto Evolution

Evolution runs independently of Factory and Docker. The old `bin/pronto-factory evolution` command forwards to `bin/pronto-evolution`.

Run the [Evolution example](acceptance.md) from the repository root:

```sh
./saytw --script ./evolution/run.nu calibrate
./saytw --script ./evolution/run.nu replay
./saytw --script ./evolution/run.nu lookup
./saytw --script ./evolution/verify.nu
```

`bin/pronto-evolution calibrate` and `replay` call the same Sayt script. Calibration checks the shipping rule in memory. Replay creates a fresh directory per trial and runs a bundled JavaScript rule in a worker. Only a numeric threshold can change the program. The controller scores the answers against its own checks and removes the tree. Exit 0 means calibration passed, 1 means failure and 2 means invalid command or extra positional arguments. Verification checks that both entry points agree.

Read `comparisons` in the replay JSON. `review` invites human review, `keep` retains the baseline and `inconclusive` withholds a recommendation. A lost fix or protected edit blocks review. Only identical nonempty sets of verified fixes can win on time, given a declared minimum difference. The synthetic example reports no invented timings.

`bin/pronto-evolution lookup` shows the baseline candidates relative to [the pinned shipping example](shipping). Both JavaScript files deny free shipping at exactly 5000 cents. The lookup checks `shipping.js` against a fresh CUE export and traces it to the generator and policy. The handwritten `behavior.js` owns its own comparison. The list is alphabetical, not a prediction of which edit will fix the bug.

Once Sayt, mise, CUE and Deno are cached, the example runs offline. It takes no user-supplied code or repository, credentials, board connection or publish option.

On macOS, run verification directly. Replay starts Deno under `sandbox-exec` with a clean environment, read-only staged modules and a disposable writable home. It stops if macOS cannot apply the profile, including inside another `sandbox-exec`. Verification tests the profile with Deno's own restrictions lifted. Other platforms retain the bundled Deno worker checks only. This tests trusted calibration code, not untrusted patches or the full app gate.

Regenerate the fixture with `./saytw --script tools.nu cue export ./evolution -e example --out json > evolution/example.json`.

## Run the pinned Bonk Chess gate

On an Apple Silicon Mac, point `PRONTO_REPO` at an existing, prepared Pronto checkout. The runner reads the fixed revision in [bonk.sh](bonk.sh) from local Git objects, not the current branch or working files. The only app dependency read from the working directory is the checksum-verified `apps/brawl-chess/.pronto/development/mecha-pglite-6519a8c58c6a923b` runtime.

```sh
export PRONTO_REPO=/absolute/path/to/pronto
bin/pronto-evolution bonk
# Equivalent: ./saytw --script ./evolution/run.nu bonk
```

This is an offline replay, not an installer. Use a Mac with Xcode and Command Line Tools, Homebrew coreutils and OpenSSL 4, jq, and the pinned app dependencies already cached. That includes Sayt 0.54.0, mise 2026.12.0, the app's mise and host tools, CUE modules, Deno JSR and npm packages. The runner uses the default macOS cache locations. Missing inputs fail the run. It never downloads PGlite or starts Docker.

Each invocation creates a disposable checkout and home, with no earlier Bayt results. It checks the export, queues the job on the Mac, then runs generation, a clean-tree check, lint and the full unit gate under a 30-minute deadline after admission. The inner queue shares the outer reservation. A zero exit means these checks passed. Integration, private regression checks and live proposals are separate.

The [app profile](bonk.sb) is for **trusted calibration only**. It permits localhost test servers, PostgreSQL shared memory, subprocesses and read-only access to installed tools. The sandbox denies external connections and writes outside the run directory. Never run a proposed patch under this profile.

## Check the OpenEvolve adapter on macOS

Install `openevolve==0.4.1` in a Python 3.12 virtual environment, activate it, then run:

```sh
./saytw --script tools.nu mise exec deno@2.5.0 -- "$VIRTUAL_ENV/bin/python" -B evolution/ranking.py
```

OpenEvolve's evaluator sends the bundled rankings through the native sandbox. The controller checks each result against the original lookup. The seed and reverse order preserve all paths. Adding, dropping or duplicating a path fails, and an edit outside the approved programs never reaches the worker. `owners_first` counts synthetic cases where the right source comes first. It does not measure verified repairs. This command never starts a model or accepts new proposals.
