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

wait_php() {
    timeout 40s docker compose run --rm --no-deps --entrypoint php php-client -r '
        require "/app/vendor/autoload.php";
        require "/app/src/TaskClient.php";
        require "/app/src/HttpTaskClient.php";
        $client = new HttpTaskClient("php-server:50051");
        $deadline = microtime(true) + 30;
        do {
            try {
                $client->call("ListTasks", new Demo\Tasks\V1\ListTasksRequest(["page_size" => 1]));
                exit(0);
            } catch (GrpcFailure $e) {
                fwrite(STDERR, "readiness failed: {$e->getMessage()}\n");
                sleep(1);
            }
        } while (microtime(true) < $deadline);
        exit(1);
    '
}

timeout 60s docker compose up -d --wait postgres
timeout 30s docker compose exec -T postgres psql -v ON_ERROR_STOP=1 -U tasks -d tasks -c 'CREATE TABLE IF NOT EXISTS tasks (id BIGSERIAL PRIMARY KEY, body BYTEA NOT NULL); TRUNCATE tasks RESTART IDENTITY'
GRPC_POISON=1 GRPC_SLOW=1 GRPC_WORKERS=1 timeout 60s docker compose up -d --no-deps --force-recreate go-server php-server
run_cell go-go timeout 120s docker compose run --rm --no-deps --entrypoint client go-server
wait_php
run_cell go-php timeout 120s docker compose run --rm --no-deps -e GRPC_TARGET=php-server:50051 -e SKIP_HEALTH=1 --entrypoint client go-server -slow -server php

container=$(docker compose ps -q php-server)
docker logs --since "$started" "$container" >"$results/worker-logs" 2>&1
worker_id() {
    jq -Rsr --arg title "$1" --argjson next "$2" '[split("\n")[] | fromjson? | select(.logger == "frankenphp") | .msg | fromjson? | select(.worker_id != null and .title != null or .id != null)] | (map(.title) | index($title)) as $i | if $i == null then empty elif $next then .[$i+1:][] | select(.method == "/demo.tasks.v1.TaskService/GetTask") | .worker_id else .[$i].worker_id end' "$results/worker-logs" | head -1
}
nonfatal=$(worker_id '' false)
after_nonfatal=$(worker_id '' true)
poison=$(worker_id __poison__ false)
recovered=$(worker_id __poison__ true)
slow=$(worker_id __slow__ false)
after_slow=$(worker_id __slow__ true)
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

connection_recovery() {
    ip=$(docker inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$container")
    printf '%s' "$ip" | grep -Eq '^[0-9.]+$' || return 1
    killed=$(timeout 30s docker compose exec -T postgres psql -v ON_ERROR_STOP=1 -U tasks -d tasks -tAc "SELECT count(*) FILTER (WHERE pg_terminate_backend(pid)) FROM pg_stat_activity WHERE datname = 'tasks' AND client_addr = '$ip'::inet AND backend_type = 'client backend'")
    [ "$killed" -gt 0 ] || return 1
    timeout 45s docker compose run --rm --no-deps --entrypoint php php-client -r '
        require "/app/vendor/autoload.php";
        $client = new Demo\Tasks\V1\TaskServiceClient("php-server:50051", ["credentials" => Grpc\ChannelCredentials::createInsecure()]);
        for ($i = 0; $i < 10; ++$i) {
            [, $status] = $client->ListTasks(new Demo\Tasks\V1\ListTasksRequest(["page_size" => 1]), [], ["timeout" => 3000000])->wait();
            if ($status->code === 0) { exit($i > 0 ? 0 : 1); }
            if ($status->code !== 14 || $status->details !== "Service temporarily unavailable.") { exit(1); }
        }
        exit(1);
    '
}
run_cell connection-recovery connection_recovery

reset_services() {
    timeout 45s docker compose run --rm --no-deps --entrypoint php php-client -r '
        require "/app/vendor/autoload.php";
        $client = new Demo\Tasks\V1\TaskServiceClient("php-server:50051", ["credentials" => Grpc\ChannelCredentials::createInsecure()]);
        for ($i = 0; $i < 5; ++$i) {
            [, $status] = $client->CreateTask(new Demo\Tasks\V1\CreateTaskRequest(["title" => "reset-check-$i"]), [], ["timeout" => 3000000])->wait();
            if ($status->code !== 0) { exit(1); }
        }
    ' || return 1
    docker logs --since "$started" "$container" 2>&1 | jq -Rse '
        [split("\n")[] | fromjson? | select(.logger == "frankenphp") | .msg | fromjson? | select((.title // "") | test("^reset-check-[0-4]$"))] as $calls |
        ($calls | length) == 5 and ([$calls[].title] | unique | length) == 5 and
        all($calls[]; .calls == 1 and .worker_id != null and .service_id != null and .pdo_id != null) and
        ([$calls[].worker_id] | unique | length) == 1 and
        ([$calls[].service_id] | unique | length) == 1 and
        ([$calls[].pdo_id] | unique | length) == 1
    ' >/dev/null
}
reset_passed=0
if reset_services >"$results/reset-services" 2>&1; then
    reset_passed=1
    printf 'reset-services PASS\n'
else
    printf 'reset-services FAIL\n'
    tail -12 "$results/reset-services"
    failed=1
fi

run_cell php-go run_http go-server ext
run_cell php-php run_http php-server ext
GRPC_EXT=0 timeout 1200s docker compose build php-client
run_cell http-go run_http go-server http
run_cell http-php run_http php-server http
run_cell pdo timeout 20s docker compose exec -T php-server php -r '
require "/app/vendor/autoload.php";
require "/app/src.php";
$db = new PDO(getenv("DATABASE_DSN"));
$db->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
$db->exec("SET lock_timeout = '\''200ms'\''");
$lock = new PDO(getenv("DATABASE_DSN"));
$lock->beginTransaction();
$lock->exec("LOCK TABLE tasks IN ACCESS EXCLUSIVE MODE");
$adapter = new GrpcAdapter($db, new TaskService($db), new CallCounter());
$restart = false;
$request = ["method" => "/demo.tasks.v1.TaskService/CreateTask", "body" => (new Demo\Tasks\V1\CreateTaskRequest(["title" => "pdo-test"]))->serializeToString()];
$result = $adapter->handle($request, $restart);
if ($restart || ($result["error"]["code"] ?? null) !== 14 || ($result["error"]["message"] ?? null) !== "Service temporarily unavailable.") { exit(1); }
$lock->rollBack();
if (!isset($adapter->handle($request, $restart)["body"]) || $restart) { exit(1); }
foreach (["missing", "0", "01", "9223372036854775807", "9223372036854775808", "10000000000000000000"] as $id) {
    $request = ["method" => "/demo.tasks.v1.TaskService/GetTask", "body" => (new Demo\Tasks\V1\GetTaskRequest(["id" => $id]))->serializeToString()];
    $result = $adapter->handle($request, $restart);
    if ($restart || ($result["error"]["code"] ?? null) !== 5 || !isset($result["error"]["status_bin"])) { exit(1); }
}
'
if ! grep -Fq 'canceling statement due to lock timeout' "$results/pdo"; then
    printf 'PDO locked positive control FAIL\n'
    failed=1
fi

printf '\n%-38s %-8s %-8s %-8s %-8s %-8s %-8s\n' scenario Go/Go Go/PHP PHP/Go PHP/PHP HTTP/Go HTTP/PHP
while IFS= read -r scenario; do
    printf '%-38s' "$scenario"
    for cell in go-go go-php php-go php-php http-go http-php; do
        if [ "$scenario" = 'response headers and trailers' ] && [ "$cell" != go-go ] && [ "$cell" != go-php ]; then
            printf ' %-8s' N/A
        elif grep -Fxq "PASS $scenario" "$results/$cell"; then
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
response headers and trailers
already completed and PreconditionFailure
SCENARIOS

printf '%-38s %-8s' 'slow deadline and recovery' N/A
if grep -Fxq 'PASS slow call deadline' "$results/go-php" && grep -Fxq 'PASS slow worker recovers' "$results/go-php" && [ "$slow_replaced" = 1 ]; then
    printf ' %-8s' PASS
else
    printf ' %-8s' FAIL
    failed=1
fi
printf ' %-8s %-8s %-8s %-8s\n' N/A N/A N/A N/A

printf '%-38s %-8s' 'service reset and reuse' N/A
if [ "$reset_passed" = 1 ]; then
    printf ' %-8s' PASS
else
    printf ' %-8s' FAIL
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
wait_php
run_cell parallel timeout 120s docker compose run --rm --no-deps -e GRPC_TARGET=php-server:50051 -e PARALLEL_ONLY=1 --entrypoint client go-server
container=$(docker compose ps -q php-server)
docker logs --since "$started" "$container" >"$results/parallel-logs" 2>&1
workers=$(jq -Rr 'fromjson? | select(.logger == "frankenphp") | .msg | fromjson? | select((.title // "") | test("^parallel-[0-9]+-[0-9]+$")) | .worker_id // empty' "$results/parallel-logs" | sort -u | wc -l)
if [ "$workers" -ge 2 ]; then
    printf 'parallel workers PASS (%s)\n' "$workers"
else
    printf 'parallel workers FAIL (%s)\n' "$workers"
    failed=1
fi
exit "$failed"
