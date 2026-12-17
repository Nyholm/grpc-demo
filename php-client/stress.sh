#!/bin/sh
set -eu
base=${BASE_URL:-http://127.0.0.1:8087}
results=${RESULTS_DIR:-/tmp/opencode/grpc-demo-stress}
mkdir -p "$results"
task=$(curl -fsS --max-time 10 --retry 10 --retry-delay 1 --retry-all-errors -X POST "$base/tasks" -H 'Content-Type: application/json' -d '{"title":"stress"}')
id=$(printf '%s' "$task" | jq -er '.task.id')
failed=0
failed_cells=
for threads in ${THREADS:-1 4 8 16}; do
    for concurrency in ${CONCURRENCY:-50 200}; do
        cell_failed=0
        reason=
        if docker compose rm -fs php-client; then
            attempt=0
            container=
            while [ "$attempt" -lt 30 ]; do
                attempt=$((attempt + 1))
                if ! container=$(docker compose ps -aq php-client); then
                    reason='could not check container removal'
                    break
                fi
                if [ -z "$container" ]; then break; fi
                sleep 1
            done
            if [ -n "$container" ] && [ -z "$reason" ]; then reason='previous container not removed'; fi
        else
            reason='could not remove previous container'
        fi
        if [ -z "$reason" ]; then
            if ! WORKERS=$threads docker compose up -d --no-deps --force-recreate php-client; then
                reason='container start failed'
            elif ! container=$(docker compose ps -aq php-client) || [ -z "$container" ] ||
                ! state=$(docker inspect --format '{{.State.Status}}' "$container") || [ "$state" != running ]; then
                reason='container not running after start'
            fi
        fi
        if [ -n "$reason" ]; then
            printf 'threads=%s concurrency=%s FAILED: %s\n' "$threads" "$concurrency" "$reason"
            failed=1
            failed_cells="$failed_cells $threads-$concurrency"
            continue
        fi
        curl -fsS --max-time 3 --retry 10 --retry-delay 1 --retry-all-errors "$base/tasks/$id" >/dev/null || true
        result="$results/$threads-$concurrency.json"
        if timeout 60s docker run --rm --network host ghcr.io/hatoo/oha:1.17.0 --no-tui --output-format json -z 30s -t 5s -c "$concurrency" "$base/tasks/$id" >"$result"; then :; else
            echo "load tool failed: $?"
            cell_failed=1
        fi
        printf 'threads=%s concurrency=%s ' "$threads" "$concurrency"
        if [ -s "$result" ]; then
            jq -cr '(.statusCodeDistribution // {}) as $s | (.errorDistribution // {}) as $e | ([$s[]] | add // 0) as $responses | ([$e[]] | add // 0) as $errors | ([$s | to_entries[] | select(.key | startswith("2")) | .value] | add // 0) as $ok | {requests: ($responses + $errors), errors: ($responses + $errors - $ok), errorRatePercent: (if $responses + $errors == 0 then null else 100 * ($responses + $errors - $ok) / ($responses + $errors) end), p99Seconds: .latencyPercentiles.p99, statuses: $s, transportErrors: $e}' "$result" || cell_failed=1
        else
            echo 'no load results'
            cell_failed=1
        fi
        if state=$(docker inspect --format 'state={{.State.Status}} exit={{.State.ExitCode}} restarts={{.RestartCount}}' "$container"); then
            printf '%s\n' "$state"
            if [ "$state" != 'state=running exit=0 restarts=0' ]; then cell_failed=1; fi
        else
            cell_failed=1
        fi
        docker logs "$container" >"$results/$threads-$concurrency.log" 2>&1 || true
        if grep -E 'SIGSEGV|segmentation fault' "$results/$threads-$concurrency.log"; then cell_failed=1; fi
        if code=$(curl -sS --max-time 3 -o /dev/null -w '%{http_code}' "$base/tasks/$id") && [ "$code" = 200 ]; then echo "health=responsive http=$code"; else echo "health=unhealthy http=$code"; cell_failed=1; fi
        if [ "$cell_failed" -ne 0 ]; then
            failed=1
            failed_cells="$failed_cells $threads-$concurrency"
        fi
    done
done
if [ "$failed" -ne 0 ]; then printf 'Failed cells:%s\n' "$failed_cells"; fi
printf 'Results: %s\n' "$results"
exit "$failed"
