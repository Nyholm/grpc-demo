set shell := ["sh", "-eu", "-c"]

default:
    @just --list

install:
    docker compose build go-server
    docker compose build php-client
    docker compose build php-server

run:
    docker compose up -d

update:
    docker compose build --pull go-server
    docker compose build --pull php-client
    docker compose build --pull php-server

generate:
    pb generate --all-jobs --locked

check:
    pb generate --all-jobs --locked --check

lint:
    docker run --rm -v "{{justfile_directory()}}:/workspace:ro" -w /workspace ghcr.io/greatliontech/pb:v0.4.0 lint --locked

smoke:
    docker compose run --rm --entrypoint client go-server
    sh {{justfile_directory()}}/php-client/smoke.sh

matrix:
    GRPC_EXT=1 timeout 1200s docker compose build php-client
    sh {{justfile_directory()}}/php-server/matrix.sh

load:
    sh {{justfile_directory()}}/php-server/load.sh

stress:
    sh {{justfile_directory()}}/php-client/stress.sh

patched-install:
    GRPC_PATCHED=1 docker compose build php-client

patched-run:
    GRPC_PATCHED=1 docker compose up -d

patched-stress:
    GRPC_PATCHED=1 just stress
