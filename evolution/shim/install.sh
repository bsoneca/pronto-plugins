#!/bin/sh
# Trusted, and run as the account before any step: puts the shims in front of
# the tools in one arm's home. Usage: install.sh <home>
set -eu
shim=$1/shim
installs=$1/.local/share/mise/installs
front() {
  mv "$1" "$1.real"
  cat > "$1"
  chmod 755 "$1"
}
for deno in "$installs"/github-denoland-deno/*/deno; do
  [ -f "$deno" ] && [ ! -L "${deno%/deno}" ] || continue
  # The real one keeps its name: Deno reads it.
  mkdir "$shim/deno"
  mv "$deno" "$shim/deno/deno"
  sed "s#@SELF@#$deno#" "$shim/ports.js" > "$shim/deno/ports.js"
  cat > "$deno" <<END
#!/bin/sh
case \${1:-} in
  run|test) verb=\$1; shift; exec "$shim/deno/deno" "\$verb" --preload "$shim/deno/ports.js" "\$@" ;;
esac
exec "$shim/deno/deno" "\$@"
END
  chmod 755 "$deno"
done
for tool in "$installs"/postgres-*/*/bin/initdb "$installs"/postgres-*/*/bin/pg_ctl "$installs"/postgres-*/*/bin/postgres "$installs"/postgres-*/*/bin/psql; do
  [ -f "$tool" ] && [ ! -L "$(dirname "$(dirname "$tool")")" ] || continue
  front "$tool" <<END
#!/bin/sh
export DYLD_INSERT_LIBRARIES="$shim/user.dylib"
exec "$tool.real" "\$@"
END
done
