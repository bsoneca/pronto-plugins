# Exercise the two public entry points, including their exit codes.
def main [] {
    if $nu.os-info.name == 'macos' {
        ^./saytw --script tools.nu mise exec deno@2.5.0 -- /bin/sh evolution/native-check.sh
    }
    let script = './evolution/run.nu'
    let owners = ^./saytw --script $script lookup | from json
    if ($owners != (^bin/pronto-evolution lookup | from json)) or (
        $owners != {'shipping.js': [generate.cue policy.cue], 'behavior.js': [behavior.js]}) {
        error make {msg: 'Unexpected source lookup for the two shipping bugs'}
    }
    let original = ^./saytw --script $script calibrate | from json
    let first = do {
        cd evolution
        ^../saytw --script ./run.nu replay
    }
    let second = ^bin/pronto-evolution replay
    let report = $first | from json
    if ($first != $second) or (not $original.ok) or (($report | reject comparisons) != $original) {
        error make {msg: 'Replay differs between runs or disagrees with calibration'}
    }
    let pairs = $report.comparisons
    if ($pairs.repair.verdict != 'review') or ($pairs.repair.gained != [shipping]) or (
        $pairs.testEdit.verdict != 'keep') or ($pairs.testEdit.lost != [shipping]) or (
        $pairs.missingVerifier.verdict != 'inconclusive') or ($pairs.missingVerifier.incomplete != [shipping]) {
        error make {msg: 'Unexpected paired verdicts'}
    }
    let extra = do { ^./saytw --script $script replay extra } | complete
    let publish = do { ^bin/pronto-evolution replay --publish } | complete
    let override = do { ^bin/pronto-evolution bonk HEAD } | complete
    if ($extra.exit_code != 2) or ($publish.exit_code != 2) or ($override.exit_code != 2) {
        error make {msg: 'Expected usage exit 2 for extra arguments'}
    }
    if $nu.os-info.name == 'macos' {
        let missing = with-env {PRONTO_REPO: ''} { do { ^./saytw --script $script bonk } | complete }
        if ($missing.exit_code == 0) or ($missing.stderr not-like 'set PRONTO_REPO') {
            error make {msg: 'Bonk must refuse to run without a prepared local checkout'}
        }
    }
    print 'OK: calibration, repeatable replay, paired verdicts and argument refusal'
}
