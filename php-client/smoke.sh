#!/bin/sh
set -eu
base=${BASE_URL:-http://127.0.0.1:8087}
task=$(curl -fsS --max-time 10 -X POST "$base/tasks" -H 'Content-Type: application/json' -d '{"title":"demo","payload":"AP8=","tags":["one","two"]}')
id=$(printf '%s' "$task" | jq -er '.task.id')
printf '%s' "$task" | jq -e '.task.title == "demo" and .task.payload == "AP8=" and .task.tags == ["one", "two"] and .task.createdAt != null' >/dev/null
curl -fsS "$base/tasks/$id" | jq -e --arg id "$id" '.task.id == $id and .task.payload == "AP8=" and .task.tags == ["one", "two"]' >/dev/null
curl -fsS "$base/tasks?page_size=1" | jq -e '.tasks | length == 1' >/dev/null
curl -fsS -X POST "$base/tasks/$id/complete" | jq -e '.task.status == "TASK_STATUS_COMPLETED"' >/dev/null
curl -sS --max-time 10 -X POST "$base/tasks" -H 'Content-Type: application/json' -d '{}' | jq -e '.grpc_code == 3 and .details[0]["@type"] == "type.googleapis.com/google.rpc.BadRequest" and .details[0].fieldViolations[0].field == "title"' >/dev/null
test "$(curl -sS -o /dev/null -w '%{http_code}' "$base/tasks?page_token%5B%5D=1")" = 400
curl -sS "$base/tasks?page_token%5B%5D=1" | jq -e '.error == "Invalid page_token"' >/dev/null
curl -sS --max-time 10 "$base/tasks/missing" | jq -e '.grpc_code == 5 and .details[0]["@type"] == "type.googleapis.com/google.rpc.ErrorInfo"' >/dev/null
curl -sS --max-time 10 -X POST "$base/tasks/$id/complete" | jq -e '.grpc_code == 9 and .details[0]["@type"] == "type.googleapis.com/google.rpc.PreconditionFailure"' >/dev/null
curl -sS --max-time 10 -X POST "$base/tasks" -H 'Content-Type: application/json' -H 'X-Demo-Authorization;' -d '{"title":"no auth"}' | jq -e '.grpc_code == 16' >/dev/null
curl -sS --max-time 10 -X POST "$base/tasks" -H 'Content-Type: application/json' -H 'Idempotency;' -d '{"title":"no key"}' | jq -e '.grpc_code == 3' >/dev/null
curl -sS --max-time 10 -X POST "$base/tasks/$id/complete" -H 'X-Demo-Authorization;' | jq -e '.grpc_code == 16' >/dev/null
key="smoke-$(date +%s%N)"
first=$(curl -fsS --max-time 10 -X POST "$base/tasks" -H 'Content-Type: application/json' -H "Idempotency: $key" -d '{"title":"replay"}')
second=$(curl -fsS --max-time 10 -X POST "$base/tasks" -H 'Content-Type: application/json' -H "Idempotency: $key" -d '{"title":"replay"}')
test "$(printf '%s' "$first" | jq -r '.task.id')" = "$(printf '%s' "$second" | jq -r '.task.id')"
printf 'PASS HTTP create, get, list, complete, fidelity and errors\n'
