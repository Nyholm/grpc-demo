# gRPC client demo

An in-memory Go reference server, a PHP gRPC server, and a FrankenPHP HTTP client using the official PHP gRPC extension or Symfony HttpClient. This is a local demo without TLS. The Go server loses its tasks on restart.

Requires Docker Compose, just, curl and jq.

```sh
just install
just run
just smoke
just stress
```

`just matrix` runs the client with one worker and works with either image.

To bump image pins, edit their version tags and run `just update` to pull and rebuild them.
Bumping a pinned dependency also needs `composer update` or `go mod tidy`.

The HTTP API listens on `localhost:8087`. Create a task with `POST /tasks`, get one with `GET /tasks/{id}`, list with `GET /tasks?page_size=1&page_token=...`, and complete with `POST /tasks/{id}/complete`. JSON follows protobuf JSON mapping, so `payload` is base64 and `tags` is an array of strings.

`GRPC_CLIENT=ext` selects the PECL extension. `GRPC_CLIENT=http` selects Symfony HttpClient. `WORKERS` controls the number of FrankenPHP worker threads; one additional non-worker PHP thread is configured. Each worker reuses its client across requests.

`just stress` runs oha against one task for 30 seconds at 50 and 200 connections, with 1, 4, 8 and 16 workers. Set `THREADS=4 CONCURRENCY=200` to run one cell. It saves JSON and container logs under `/tmp/opencode/grpc-demo-stress` by default. It reports container state and a post-run responsiveness probe. The test can crash or hang the client due to upstream gRPC ZTS issues.
It exits non-zero if any cell fails; the stock image is expected to fail at 8 and 16 workers and can also crash when starting 4 workers.

## Patched grpc

Run `just patched-install`, `just patched-run` and `just patched-stress` to build and test the patched extension. To return to stock, run `just install` and `just run`.

The 1.86.1 PECL source applies these unmerged upstream patches in order: [#43856](https://github.com/grpc/grpc/pull/43856) thread-local completion queue, [#43858](https://github.com/grpc/grpc/pull/43858) channel watch lock, [#43859](https://github.com/grpc/grpc/pull/43859) root certificate lock, [#43860](https://github.com/grpc/grpc/pull/43860) persistent channel lock, and the root `config.m4` part of [#44220](https://github.com/grpc/grpc/pull/44220) for shutdown. The `php-zts-1.86.1` fork branch holds the upstream patches on fork master, not on the 1.86.1 tag.

Twenty cold starts per image at four workers had 4 stock startup crashes and 0 patched crashes. This is not a load test.

## Client matrix

On 2026-12-16, `just matrix` passed all 12 shared scenarios for Go, PHP extension and HTTP clients against both servers. It builds the HTTP client without the grpc extension and leaves that image selected; rebuild with `GRPC_EXT=1 docker compose build php-client` for the extension client.

Without the extension, 20 four-worker cold starts had no crashes. `GRPC_CLIENT=http GRPC_EXT=0 THREADS="8 16" CONCURRENCY="50 200" just stress` had no crashes; the four cells had 49–200 deadline-aborted requests at the end of their 30-second runs.

## PHP gRPC server

`php-server/` builds the raw FrankenPHP gRPC fork, generates the protobuf messages and RoadRunner service interface, and dispatches calls through `ServiceWrapper` and `Invoker`. PHP 8.5 uses protobuf C extension 5.34.2. SQLite uses WAL and the `php-server-data` volume to share tasks and idempotency responses across workers.

`just matrix` recreates both servers and the HTTP client, checks both clients against both servers, checks worker replacement and slow-call recovery, and runs 20 concurrent creates across four PHP workers. It keeps the SQLite volume. The HTTP API uses `Idempotency` and `X-Correlation-Id` headers when provided and otherwise generates an idempotency key and uses `demo` as the correlation id. Create requires a nonempty `idempotency` value. Reusing a key with the same decoded request returns its stored response, while a different request is rejected. PHP prunes keys older than 24 hours on worker start. The Go server keeps at most 10,000 keys.

Legacy demo idempotency records are discarded on upgrade. An old key can execute again.

Gaps:

- The module has no health service or reflection in raw mode.
- The module cannot return response headers or trailers.
- The app uses an autowired container, not a Symfony kernel with per-request reset.
- gRPC `UNAVAILABLE` exceptions are masked and recycle the worker because intentional and unexpected cases are not distinguished.
- Cross-language idempotency equivalence for unknown protobuf fields is not exhaustively tested.
- go.mod still marks errdetails as indirect; run go mod tidy in a follow-up.

See the [module README](https://github.com/Nyholm/frankenphp-grpc/blob/ba38e9fdaf9bc4e34eb5a6fc7237961d7b3d318b/README.md#raw-protobuf-spike) for call and worker limits.

## Server load and shutdown

On 2026-12-16 UTC, `just load` ran ghz v0.121.0 for 20 seconds per read and write cell at 1, 4 and 8 PHP workers and 50 and 200 concurrency, with a Go control. Writes use 100 rotating idempotency keys, so most calls are replays. All grid calls returned OK and all probes passed. The run took 638 seconds.

| Check | Result |
|---|---|
| Recycling, 100 requests per thread | 368,783 OK; 3,690 worker IDs |
| Poison at 5/s | 403,703 reads OK; 99 masked Internal |
| SIGTERM | 50 in-flight reads OK; slow call DeadlineExceeded at 3.079 s; exit 0 after 2.365 s |
| One worker, concurrency 400 | 550,962 OK; recovery probe passed |
