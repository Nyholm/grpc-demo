#!/bin/sh
set -eu

results=$(mktemp -d)
trap 'rm -rf "$results"' EXIT
failed=0

run_cell() {
    name=$1
    shift
    if "$@" >"$results/$name" 2>&1; then
        printf '%s PASS\n' "$name"
    else
        printf '%s FAIL\n' "$name"
        tail -12 "$results/$name"
        failed=1
    fi
}

run_http() {
    GRPC_TARGET="$1:50051" GRPC_CLIENT=ext WORKERS=1 timeout 45s docker compose up -d --no-deps --force-recreate php-client || return 1
    timeout 20s curl -fsS --max-time 3 --retry 10 --retry-delay 1 --retry-all-errors --retry-max-time 15 http://127.0.0.1:8087/tasks >/dev/null || return 1
    timeout 120s sh php-client/smoke.sh
}

GRPC_WORKERS=1 timeout 60s docker compose up -d --no-deps --force-recreate go-server php-server
run_cell go-go timeout 120s docker compose run --rm --no-deps --entrypoint client go-server
run_cell go-php timeout 120s docker compose run --rm --no-deps -e GRPC_TARGET=php-server:50051 -e SKIP_HEALTH=1 --entrypoint client go-server

container=$(docker compose ps -q php-server)
docker logs "$container" >"$results/worker-logs" 2>&1
worker_id() {
    jq -Rr --arg label "$1" 'fromjson? | select(.logger == "frankenphp") | .msg | fromjson? | select(.correlation_id == $label) | .worker_id // empty' "$results/worker-logs" | tail -1
}
nonfatal=$(worker_id worker-nonfatal)
after_nonfatal=$(worker_id worker-after-nonfatal)
poison=$(worker_id worker-poison)
recovered=$(worker_id worker-recovered)
if [ -n "$nonfatal" ] && [ "$nonfatal" = "$after_nonfatal" ] && [ -n "$poison" ] && [ -n "$recovered" ] && [ "$poison" != "$recovered" ]; then
    printf 'worker survival and replacement PASS\n'
else
    printf 'worker survival and replacement FAIL\n'
    failed=1
fi

run_cell php-go run_http go-server
run_cell php-php run_http php-server

printf '\n%-38s %-8s %-8s %-8s %-8s\n' scenario Go/Go Go/PHP PHP/Go PHP/PHP
while IFS= read -r scenario; do
    printf '%-38s' "$scenario"
    for cell in go-go go-php php-go php-php; do
        if grep -Fxq "PASS $scenario" "$results/$cell"; then
            printf ' %-8s' PASS
        else
            printf ' %-8s' FAIL
            failed=1
        fi
    done
    printf '\n'
done <<'SCENARIOS'
create
get and fidelity
create second
list
next page
complete
empty title and BadRequest
unknown id and ErrorInfo
already completed and PreconditionFailure
missing authorization
missing idempotency
complete without authorization
idempotency replay
SCENARIOS

for scenario in 'unexpected error is masked' 'worker recovers' 'corrupt body is masked'; do
    if grep -Fxq "PASS $scenario" "$results/go-php"; then
        printf '%s PASS\n' "$scenario"
    else
        printf '%s FAIL\n' "$scenario"
        failed=1
    fi
done

GRPC_WORKERS=4 timeout 60s docker compose up -d --no-deps --force-recreate php-server
run_cell parallel timeout 120s docker compose run --rm --no-deps -e GRPC_TARGET=php-server:50051 -e PARALLEL_ONLY=1 --entrypoint client go-server
container=$(docker compose ps -q php-server)
docker logs "$container" >"$results/parallel-logs" 2>&1
workers=$(jq -Rr 'fromjson? | select(.logger == "frankenphp") | .msg | fromjson? | select(.correlation_id | test("^parallel-[0-9]+-[0-9]+$")) | .worker_id // empty' "$results/parallel-logs" | sort -u | wc -l)
if [ "$workers" -ge 2 ]; then
    printf 'parallel workers PASS (%s)\n' "$workers"
else
    printf 'parallel workers FAIL (%s)\n' "$workers"
    failed=1
fi
exit "$failed"
