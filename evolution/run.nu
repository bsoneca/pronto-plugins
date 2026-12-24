def main [command?: string, ...extra: string] {
    cd ($env.FILE_PWD | path dirname)
    let registered = ($command != null and $command =~ '^[a-z][a-z0-9-]*$' and ($"evolution/cases/($command).json" | path exists))
    if ($extra | is-not-empty) or (not $registered and $command not-in [calibrate replay lookup academy]) {
        print --stderr 'usage: ./saytw --script ./evolution/run.nu calibrate|replay|lookup|bonk|academy'
        exit 2
    }
    if $command == 'academy' {
        ^./saytw --script tools.nu mise exec deno@2.5.0 -- /bin/bash evolution/academy.sh
        return
    }
    if $registered {
        ^/bin/bash evolution/gate.sh $command
        return
    }
    let args = [exec deno@2.5.0 -- deno run --no-config --cached-only --no-prompt]
    if $command == 'lookup' {
        let build = ^./saytw --script tools.nu cue export ./evolution/shipping --out json | from json
        if ($build.source + (char nl)) != (open --raw evolution/shipping/shipping.js) {
            error make {msg: 'Shipping output differs from the pinned generator'}
        }
        let ownership = $build | select output inputs | to json --raw
        ^./saytw --script tools.nu mise ...$args evolution/lookup.js $ownership
        return
    }
    if $command == 'calibrate' {
        ^./saytw --script tools.nu mise ...$args evolution/calibrate.js
        return
    }
    let root = mktemp --directory | path expand
    let result = try {
        if $nu.os-info.name == 'macos' {
            let src = $root | path join src
            let scratch = $root | path join scratch
            mkdir $src $scratch
            cp evolution/replay.js evolution/calibrate.js evolution/compare.js evolution/example.json $src
            ^./saytw --script tools.nu mise exec deno@2.5.0 -- /bin/sh evolution/native.sh $src $scratch replay.js | complete
        } else {
            ^./saytw --script tools.nu mise ...$args --unstable-worker-options $"--allow-read=($root)" $"--allow-write=($root)" evolution/replay.js $root | complete
        }
    } finally { rm --recursive $root }
    print --no-newline $result.stdout
    print --stderr --no-newline $result.stderr
    exit $result.exit_code
}
