set shell := ["sh", "-eu", "-c"]

default:
    @just --list

install:
    docker compose build go-server
    docker compose build php-client

run:
    docker compose up -d

update:
    docker compose build --pull go-server
    docker compose build --pull php-client

lint:
    docker run --rm -v "{{justfile_directory()}}:/workspace" -w /workspace bufbuild/buf:1.76.0 lint

smoke:
    docker compose run --rm --entrypoint client go-server
    sh {{justfile_directory()}}/php-client/smoke.sh

stress:
    sh {{justfile_directory()}}/php-client/stress.sh

patched-install:
    GRPC_PATCHED=1 docker compose build php-client

patched-run:
    GRPC_PATCHED=1 docker compose up -d

patched-stress:
    GRPC_PATCHED=1 just stress
