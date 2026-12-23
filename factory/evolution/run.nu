def main [command?: string, ...extra: string] {
    if ($extra | is-not-empty) or ($command not-in [calibrate replay lookup]) {
        print --stderr 'usage: ./saytw --script ./factory/evolution/run.nu calibrate|replay|lookup'
        exit 2
    }
    cd ($env.FILE_PWD | path dirname | path dirname)
    let args = [exec deno@2.5.0 -- deno run --no-config --cached-only --no-prompt]
    if $command == 'lookup' {
        let build = ^./saytw --script tools.nu cue export ./factory/evolution/shipping --out json | from json
        if ($build.source + (char nl)) != (open --raw factory/evolution/shipping/shipping.js) {
            error make {msg: 'Shipping output differs from the pinned generator'}
        }
        let ownership = $build | select output inputs | to json --raw
        ^./saytw --script tools.nu mise ...$args factory/evolution/lookup.js $ownership
        return
    }
    if $command == 'calibrate' {
        ^./saytw --script tools.nu mise ...$args factory/evolution/calibrate.js
        return
    }
    let root = mktemp --directory | path expand
    let result = try {
        ^./saytw --script tools.nu mise ...$args --unstable-worker-options $"--allow-read=($root)" $"--allow-write=($root)" factory/evolution/replay.js $root | complete
    } finally { rm --recursive $root }
    print --no-newline $result.stdout
    print --stderr --no-newline $result.stderr
    exit $result.exit_code
}
