def main [command?: string, ...extra: string] {
    if ($extra | is-not-empty) or ($command not-in [calibrate replay lookup bonk]) {
        print --stderr 'usage: ./saytw --script ./evolution/run.nu calibrate|replay|lookup|bonk'
        exit 2
    }
    cd ($env.FILE_PWD | path dirname)
    if $command == 'bonk' {
        ^/bin/bash evolution/bonk.sh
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
