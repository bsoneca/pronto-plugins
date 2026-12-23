def main [command?: string, ...extra: string] {
    if ($extra | is-not-empty) or ($command not-in [calibrate replay]) {
        print --stderr 'usage: ./saytw --script ./factory/evolution/run.nu calibrate|replay'
        exit 2
    }
    let args = [exec deno@2.5.0 -- deno run --no-config --cached-only --no-prompt]
    if $command == 'calibrate' {
        ^./saytw --script tools.nu mise ...$args factory/evolution/calibrate.js
        return
    }
    let root = mktemp --directory | path expand
    let result = do {
        ^./saytw --script tools.nu mise ...$args $"--allow-read=($root)" $"--allow-write=($root)" factory/evolution/replay.js $root
    } | complete
    rm --recursive $root
    print --no-newline $result.stdout
    print --stderr --no-newline $result.stderr
    exit $result.exit_code
}
