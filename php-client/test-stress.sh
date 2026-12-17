#!/bin/sh
set -eu
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
export dir
mkdir "$dir/bin"
cat >"$dir/bin/curl" <<'EOF'
#!/bin/sh
echo '{"task":{"id":"test"}}'
EOF
cat >"$dir/bin/jq" <<'EOF'
#!/bin/sh
echo test
EOF
cat >"$dir/bin/docker" <<'EOF'
#!/bin/sh
case "$1 $2" in
    'compose rm') rm -f "$dir/container" ;;
    'compose ps') [ ! -f "$dir/container" ] || echo container ;;
    'compose up') [ "$WORKERS" != 1 ] || exit 1; touch "$dir/container" ;;
    'inspect --format') echo exited ;;
    'run --rm') touch "$dir/load"; exit 1 ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$dir/bin/"*
if PATH="$dir/bin:$PATH" RESULTS_DIR="$dir/results" THREADS='1 2' CONCURRENCY=50 sh "$(dirname "$0")/stress.sh" >"$dir/output" 2>&1; then
    echo 'stress unexpectedly succeeded' >&2
    exit 1
fi
grep -Fx 'threads=1 concurrency=50 FAILED: container start failed' "$dir/output"
grep -Fx 'threads=2 concurrency=50 FAILED: container not running after start' "$dir/output"
grep -Fx 'Failed cells: 1-50 2-50' "$dir/output"
test ! -e "$dir/load"
