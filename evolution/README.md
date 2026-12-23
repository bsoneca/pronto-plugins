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

## Check the OpenEvolve adapter on macOS

Install `openevolve==0.4.1` in a Python 3.12 virtual environment, activate it, then run:

```sh
./saytw --script tools.nu mise exec deno@2.5.0 -- "$VIRTUAL_ENV/bin/python" -B evolution/ranking.py
```

OpenEvolve's evaluator sends the bundled rankings through the native sandbox. The controller checks each result against the original lookup. The seed and reverse order preserve all paths. Adding, dropping or duplicating a path fails, and an edit outside the approved programs never reaches the worker. `owners_first` counts synthetic cases where the right source comes first. It does not measure verified repairs. This command never starts a model or accepts new proposals.
