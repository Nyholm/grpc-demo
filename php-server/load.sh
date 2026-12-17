#!/bin/sh
set -eu
root=$(realpath "$(dirname "$0")/..")
results=${RESULTS_DIR:-/tmp/opencode/grpc-demo-load}
mkdir -p "$results"
start=$(date +%s)
failed=
stage=setup
cleanup=0
trap 'code=$?; if [ "$cleanup" = 1 ]; then timeout 30s docker compose exec -T postgres psql -v ON_ERROR_STOP=1 -U tasks -d tasks -c "TRUNCATE tasks RESTART IDENTITY" || code=1; fi; if [ "$code" -ne 0 ]; then printf "Failed cells:%s\n" "${failed:- $stage}"; fi; exit "$code"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
timeout 60s docker compose up -d --wait postgres
cleanup=1
timeout 30s docker compose exec -T postgres psql -v ON_ERROR_STOP=1 -U tasks -d tasks -c 'CREATE TABLE IF NOT EXISTS tasks (id BIGSERIAL PRIMARY KEY, body BYTEA NOT NULL); TRUNCATE tasks RESTART IDENTITY'
timeout 600s docker run --rm --user "$(id -u):$(id -g)" -e CGO_ENABLED=0 -e GOBIN=/out -e GOCACHE=/tmp/cache -e GOPATH=/tmp/go -v "$results:/out" -w /tmp golang:1.25.8-bookworm go install github.com/bojand/ghz/cmd/ghz@v0.121.0
timeout 1200s docker compose --parallel 1 --progress quiet build go-server php-server

ghz() {
    timeout "${GHZ_TIMEOUT:-45s}" docker run --rm --network host -v "$root/proto:/proto:ro" -v "$results/ghz:/ghz:ro" --entrypoint /ghz alpine:3.21 --insecure --proto /proto/demo/tasks/v1/tasks.proto "$@"
}
report() {
    jq -c '{requests: .count, statuses: .statusCodeDistribution, errors: .errorDistribution, p99_ms: ([(.latencyDistribution // [])[] | select(.percentage == 99) | .latency / 1000000][0] // null)}' "$1"
}
state() {
    docker inspect --format 'state={{.State.Status}} exit={{.State.ExitCode}} restarts={{.RestartCount}}' "$1"
}
probe() {
    ghz --call demo.tasks.v1.TaskService/GetTask -d "{\"id\":\"$2\"}" -n 1 -t 5s -O json "127.0.0.1:$1" | jq -e '.statusCodeDistribution.OK == 1' >/dev/null
}
mark() {
    echo "FAIL $1"
    failed="$failed $1"
}
seed() {
    deadline=$(($(date +%s) + 30))
    while :; do
        response=$(GHZ_TIMEOUT=3s ghz --call demo.tasks.v1.TaskService/ListTasks -d '{"page_size":1}' -n 1 -t 1s -O json "127.0.0.1:$1") || response=
        if printf '%s\n' "$response" | jq -e '.statusCodeDistribution.OK == 1' >/dev/null; then
            break
        fi
        printf 'seed readiness failed: %s\n' "$response" >&2
        if [ "$(date +%s)" -ge "$deadline" ]; then return 1; fi
        sleep 1
    done
    if ! response=$(ghz --call demo.tasks.v1.TaskService/CreateTask -d '{"title":"load-seed"}' -n 1 -t 5s -O json "127.0.0.1:$1"); then
        printf 'seed create command failed\n' >&2
        return 1
    fi
    if ! printf '%s\n' "$response" | jq -e '.statusCodeDistribution.OK == 1' >/dev/null; then
        printf 'seed create failed: %s\n' "$response" >&2
        return 1
    fi
}
run_cell() {
    service=$1 threads=$2 concurrency=$3 method=$4
    name="$service-$threads-$concurrency-$method"
    stage=$name
    if [ "$service" = php-server ]; then
        GRPC_WORKERS="$threads" GRPC_MAX_REQUESTS=0 GRPC_POISON=0 GRPC_SLOW=0 timeout 60s docker compose up -d --no-deps --force-recreate php-server
        port=50051
    else
        timeout 60s docker compose up -d --no-deps --force-recreate go-server
        port=50052
    fi
    container=$(docker compose ps -aq "$service")
    if ! seed "$port"; then mark "$name-seed"; return; fi
    if [ "$service" = php-server ]; then
        task=$(timeout 30s docker compose exec -T postgres psql -U tasks -d tasks -tAc 'SELECT min(id) FROM tasks')
    else
        task=1
    fi
    if [ "$method" = read ]; then
        call=GetTask
        data="{\"id\":\"$task\"}"
    else
        call=CreateTask
        data='{"title":"load-write"}'
    fi
    if ! ghz --call "demo.tasks.v1.TaskService/$call" -d "$data" -z 20s --duration-stop=wait -t 5s -c "$concurrency" -O json "127.0.0.1:$port" >"$results/$name.json"; then
        mark "$name-ghz"
        docker logs --tail 30 "$container"
        return
    fi
    printf '%s ' "$name"
    report "$results/$name.json"
    current=$(state "$container")
    printf '%s ' "$current"
    if [ "$current" != 'state=running exit=0 restarts=0' ]; then mark "$name-state"; fi
    if probe "$port" "$task"; then echo 'probe=ok'; else mark "$name-probe"; fi
    if ! jq -e '.count > 0 and (.statusCodeDistribution.OK // 0) == .count' "$results/$name.json" >/dev/null; then
        mark "$name-status"
        docker logs --tail 30 "$container"
    fi
}

for threads in 1 4 8; do
    for concurrency in 50 200; do
        for method in read write; do
            for service in go-server php-server; do
                run_cell "$service" "$threads" "$concurrency" "$method"
            done
        done
    done
done

stage=recycling
GRPC_WORKERS=4 GRPC_MAX_REQUESTS=100 GRPC_POISON=0 GRPC_SLOW=0 timeout 60s docker compose up -d --no-deps --force-recreate php-server
container=$(docker compose ps -aq php-server)
seed 50051
task=$(timeout 30s docker compose exec -T postgres psql -U tasks -d tasks -tAc 'SELECT min(id) FROM tasks')
ghz --call demo.tasks.v1.TaskService/GetTask -d "{\"id\":\"$task\"}" -z 20s --duration-stop=wait -t 5s -c 50 -O json 127.0.0.1:50051 >"$results/recycling.json"
workers=$(docker logs "$container" 2>&1 | jq -Rr 'fromjson? | select(.logger == "frankenphp") | .msg | fromjson? | .worker_id // empty' | sort -u | wc -l)
printf 'recycling workers=%s ' "$workers"; report "$results/recycling.json"
if [ "$workers" -le 4 ] || ! jq -e '.count > 0 and (.statusCodeDistribution.OK // 0) == .count' "$results/recycling.json" >/dev/null || [ "$(state "$container")" != 'state=running exit=0 restarts=0' ] || ! probe 50051 "$task"; then mark recycling; fi

stage=poison
GRPC_WORKERS=4 GRPC_MAX_REQUESTS=0 GRPC_POISON=1 GRPC_SLOW=0 timeout 60s docker compose up -d --no-deps --force-recreate php-server
container=$(docker compose ps -aq php-server)
seed 50051
timeout 45s docker run --rm --network host -v "$root/proto:/proto:ro" -v "$results:/out" --entrypoint sh alpine:3.21 -c '
    /out/ghz --insecure --proto /proto/demo/tasks/v1/tasks.proto --call demo.tasks.v1.TaskService/GetTask -d "{\"id\":\"$1\"}" -z 20s --duration-stop=wait -t 5s -c 50 -O json 127.0.0.1:50051 > /out/poison-read.json & p=$!
    /out/ghz --insecure --proto /proto/demo/tasks/v1/tasks.proto --call demo.tasks.v1.TaskService/CreateTask -d "{\"title\":\"__poison__\"}" -z 20s --duration-stop=wait -t 5s -c 1 -r 5 --count-errors -O json 127.0.0.1:50051 > /out/poison-write.json; a=$?
    wait "$p"; b=$?; exit $((a || b))
' sh "$task"
printf 'poison reads '; report "$results/poison-read.json"
printf 'poison writes '; report "$results/poison-write.json"
if ! jq -e '.count > 0 and (.statusCodeDistribution.OK // 0) == .count' "$results/poison-read.json" >/dev/null || ! jq -e '.count > 0 and (.statusCodeDistribution.Internal // 0) == .count and ([.errorDistribution | keys[] | contains("Internal error.")] | all)' "$results/poison-write.json" >/dev/null || [ "$(state "$container")" != 'state=running exit=0 restarts=0' ] || ! probe 50051 "$task"; then mark poison; fi

stage=sigterm
GRPC_WORKERS=4 GRPC_MAX_REQUESTS=0 GRPC_POISON=0 GRPC_SLOW=1 timeout 60s docker compose up -d --no-deps --force-recreate php-server
container=$(docker compose ps -aq php-server)
seed 50051
timeout 35s docker run --rm --network host -v "$root/proto:/proto:ro" -v "$results:/out" --entrypoint sh alpine:3.21 -c '
    /out/ghz --insecure --proto /proto/demo/tasks/v1/tasks.proto --call demo.tasks.v1.TaskService/GetTask -d "{\"id\":\"$1\"}" -z 4s --duration-stop=wait -t 3s -c 50 -O json 127.0.0.1:50051 > /out/term-read.json & p=$!
    /out/ghz --insecure --proto /proto/demo/tasks/v1/tasks.proto --call demo.tasks.v1.TaskService/CreateTask -d "{\"title\":\"__slow__\"}" -n 1 -c 1 -t 10s --count-errors -O json 127.0.0.1:50051 > /out/term-slow.json; a=$?
    wait "$p"; b=$?; exit $((a || b))
' sh "$task" & load=$!
sleep 2
stop_start=$(date +%s%N)
timeout 35s docker stop -t 30 "$container"
stop_ms=$((($(date +%s%N) - stop_start) / 1000000))
if ! wait "$load"; then mark sigterm-load; fi
docker logs "$container" >"$results/term.log" 2>&1
signal=$(jq -Rr 'fromjson? | select(.msg == "shutting down apps, then terminating" and .signal == "SIGTERM") | .ts' "$results/term.log" | tail -1)
printf 'sigterm stop_ms=%s %s slow=' "$stop_ms" "$(state "$container")"; report "$results/term-slow.json"
printf 'sigterm reads '; report "$results/term-read.json"
if [ -n "$signal" ]; then
    jq -c --argjson signal "$signal" '[.details[] | (.timestamp | capture("^(?<whole>[^.]+)\\.(?<frac>[0-9]+)Z$") | (.whole + "Z" | fromdateiso8601) + ("0." + .frac | tonumber)) as $end | select($end - (.latency / 1000000000) < $signal and $end >= $signal) | .status] | group_by(.) | map({key: .[0], value: length}) | from_entries' "$results/term-read.json" > "$results/term-inflight.json"
    printf 'sigterm in-flight '; cat "$results/term-inflight.json"
    if ! jq -e '(.OK // 0) > 0 and (keys - ["OK"] | length) == 0' "$results/term-inflight.json" >/dev/null; then mark sigterm-inflight; fi
else
    mark sigterm-signal
fi
if [ "$(state "$container")" != 'state=exited exit=0 restarts=0' ] || ! jq -e '.count == 1 and .statusCodeDistribution.DeadlineExceeded == 1 and .details[0].latency >= 3000000000 and .details[0].latency <= 5000000000' "$results/term-slow.json" >/dev/null || ! jq -e '(.statusCodeDistribution.Unavailable // 0) > 0' "$results/term-read.json" >/dev/null || ! grep -q '"method":"/demo.tasks.v1.TaskService/CreateTask"' "$results/term.log" || [ "$stop_ms" -ge 30000 ]; then mark sigterm; fi

stage=saturation
GRPC_WORKERS=1 GRPC_MAX_REQUESTS=0 GRPC_POISON=0 GRPC_SLOW=0 timeout 60s docker compose up -d --no-deps --force-recreate php-server
container=$(docker compose ps -aq php-server)
seed 50051
ghz --call demo.tasks.v1.TaskService/GetTask -d "{\"id\":\"$task\"}" -z 20s --duration-stop=wait -t 5s -c 400 -O json 127.0.0.1:50051 >"$results/saturation.json"
printf 'saturation '; report "$results/saturation.json"
current=$(state "$container")
printf '%s ' "$current"
if probe 50051 "$task"; then echo 'probe=ok'; else mark saturation-probe; fi
if [ "$current" != 'state=running exit=0 restarts=0' ] || ! jq -e '.count > 0 and (.statusCodeDistribution | keys - ["OK", "Unavailable", "DeadlineExceeded"] | length) == 0' "$results/saturation.json" >/dev/null; then mark saturation; fi
printf 'duration_seconds=%s results=%s\n' "$(($(date +%s) - start))" "$results"
if [ -n "$failed" ]; then exit 1; fi
