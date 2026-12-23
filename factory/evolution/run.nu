use tools.nu [run-mise]

def main [command: string] {
    let args = [exec deno@2.5.0 -- deno run --no-config --cached-only --no-prompt]
    if $command == 'calibrate' {
        run-mise ...$args factory/evolution/calibrate.js
        return
    }
    if $command != 'replay' { exit 2 }
    let root = mktemp --directory | path expand
    let result = do {
        run-mise ...$args $"--allow-read=($root)" $"--allow-write=($root)" factory/evolution/replay.js $root
    } | complete
    rm --recursive $root
    print --no-newline $result.stdout
    print --stderr --no-newline $result.stderr
    exit $result.exit_code
}
