#!/bin/sh
set -eu

results=$(mktemp -d)
trap 'rm -rf "$results"' EXIT
failed=0
started=$(date -u +%Y-%m-%dT%H:%M:%SZ)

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
    GRPC_TARGET="$1:50051" GRPC_CLIENT="$2" WORKERS=1 timeout 45s docker compose up -d --no-deps --force-recreate php-client || return 1
    timeout 20s curl -fsS --max-time 3 --retry 10 --retry-delay 1 --retry-all-errors --retry-max-time 15 http://127.0.0.1:8087/tasks >/dev/null || return 1
    timeout 120s sh php-client/smoke.sh
}

GRPC_POISON=1 GRPC_SLOW=1 GRPC_WORKERS=1 timeout 60s docker compose up -d --no-deps --force-recreate go-server php-server
run_cell go-go timeout 120s docker compose run --rm --no-deps --entrypoint client go-server
run_cell go-php timeout 120s docker compose run --rm --no-deps -e GRPC_TARGET=php-server:50051 -e SKIP_HEALTH=1 --entrypoint client go-server -slow

container=$(docker compose ps -q php-server)
docker logs --since "$started" "$container" >"$results/worker-logs" 2>&1
worker_id() {
    jq -Rr --arg label "$1" 'fromjson? | select(.logger == "frankenphp") | .msg | fromjson? | select(.correlation_id == $label) | .worker_id // empty' "$results/worker-logs" | tail -1
}
nonfatal=$(worker_id worker-nonfatal)
after_nonfatal=$(worker_id worker-after-nonfatal)
poison=$(worker_id worker-poison)
recovered=$(worker_id worker-recovered)
slow=$(worker_id worker-slow)
after_slow=$(worker_id worker-after-slow)
if [ -n "$nonfatal" ] && [ "$nonfatal" = "$after_nonfatal" ] && [ -n "$poison" ] && [ -n "$recovered" ] && [ "$poison" != "$recovered" ]; then
    printf 'worker survival and replacement PASS\n'
else
    printf 'worker survival and replacement FAIL\n'
    failed=1
fi
slow_replaced=0
if [ -n "$slow" ] && [ -n "$after_slow" ] && [ "$slow" != "$after_slow" ] && grep -Fq 'Maximum execution time of 4 seconds exceeded' "$results/worker-logs"; then
    slow_replaced=1
    printf 'slow worker replacement PASS\n'
else
    printf 'slow worker replacement FAIL\n'
    failed=1
fi
grep '^slow ' "$results/go-php" || :

run_cell php-go run_http go-server ext
run_cell php-php run_http php-server ext
GRPC_EXT=0 timeout 1200s docker compose build php-client
run_cell http-go run_http go-server http
run_cell http-php run_http php-server http
run_cell pdo timeout 20s docker compose exec -T php-server php -r '
require "/app/vendor/autoload.php";
require "/app/src.php";
$file = tempnam(sys_get_temp_dir(), "grpc-pdo-");
register_shutdown_function(static fn () => unlink($file));
$db = new PDO("sqlite:".$file);
$db->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
$db->exec("PRAGMA busy_timeout = 0");
$db->exec("CREATE TABLE tasks (id INTEGER PRIMARY KEY AUTOINCREMENT, body BLOB NOT NULL)");
$db->exec("CREATE TABLE idempotency (key TEXT PRIMARY KEY, request_hash TEXT NOT NULL, created_at INTEGER NOT NULL, body BLOB NOT NULL)");
$lock = new PDO("sqlite:".$file);
$lock->exec("BEGIN IMMEDIATE");
$adapter = new GrpcAdapter($db);
$restart = false;
$request = ["method" => "/demo.tasks.v1.TaskService/CreateTask", "metadata" => ["idempotency" => ["pdo-test"], "x-correlation-id" => ["pdo-test"]], "body" => (new Demo\Tasks\V1\CreateTaskRequest(["title" => "pdo-test"]))->serializeToString()];
$result = $adapter->handle($request, $restart);
if ($restart || ($result["error"]["code"] ?? null) !== 14 || ($result["error"]["message"] ?? null) !== "Service temporarily unavailable.") { exit(1); }
$lock->exec("ROLLBACK");
if (!isset($adapter->handle($request, $restart)["body"]) || $restart) { exit(1); }
'
if ! grep -Fq 'database is locked' "$results/pdo"; then
    printf 'PDO locked positive control FAIL\n'
    failed=1
fi

printf '\n%-38s %-8s %-8s %-8s %-8s %-8s %-8s\n' scenario Go/Go Go/PHP PHP/Go PHP/PHP HTTP/Go HTTP/PHP
while IFS= read -r scenario; do
    printf '%-38s' "$scenario"
    for cell in go-go go-php php-go php-php http-go http-php; do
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
missing idempotency
idempotency replay
idempotency mismatch
SCENARIOS

for scenario in 'wire equivalent' 'wire different'; do
    printf '%-38s' "$scenario"
    for cell in go-go go-php; do
        if grep -Fxq "PASS $scenario" "$results/$cell"; then
            printf ' %-8s' PASS
        else
            printf ' %-8s' FAIL
            failed=1
        fi
    done
    printf ' %-8s %-8s %-8s %-8s\n' N/A N/A N/A N/A
done

printf '%-38s %-8s' 'slow deadline and recovery' N/A
if grep -Fxq 'PASS slow call deadline' "$results/go-php" && grep -Fxq 'PASS slow worker recovers' "$results/go-php" && [ "$slow_replaced" = 1 ]; then
    printf ' %-8s' PASS
else
    printf ' %-8s' FAIL
    failed=1
fi
printf ' %-8s %-8s %-8s %-8s\n' N/A N/A N/A N/A

for scenario in 'unexpected error is masked' 'worker recovers' 'corrupt body is masked' 'slow call deadline' 'slow worker recovers'; do
    if grep -Fxq "PASS $scenario" "$results/go-php"; then
        printf '%s PASS\n' "$scenario"
    else
        printf '%s FAIL\n' "$scenario"
        failed=1
    fi
done

GRPC_POISON=0 GRPC_SLOW=0 GRPC_WORKERS=4 timeout 60s docker compose up -d --no-deps --force-recreate php-server
run_cell parallel timeout 120s docker compose run --rm --no-deps -e GRPC_TARGET=php-server:50051 -e PARALLEL_ONLY=1 --entrypoint client go-server
container=$(docker compose ps -q php-server)
docker logs --since "$started" "$container" >"$results/parallel-logs" 2>&1
workers=$(jq -Rr 'fromjson? | select(.logger == "frankenphp") | .msg | fromjson? | select(.correlation_id | test("^parallel-[0-9]+-[0-9]+$")) | .worker_id // empty' "$results/parallel-logs" | sort -u | wc -l)
if [ "$workers" -ge 2 ]; then
    printf 'parallel workers PASS (%s)\n' "$workers"
else
    printf 'parallel workers FAIL (%s)\n' "$workers"
    failed=1
fi
exit "$failed"
