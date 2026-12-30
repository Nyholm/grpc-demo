# gRPC client demo

An in-memory Go reference server, a PHP gRPC server, and a FrankenPHP HTTP client using the official PHP gRPC extension or Symfony HttpClient. This is a local demo without TLS. The Go server loses its tasks on restart; Postgres keeps PHP server tasks in a volume.

Requires Docker Compose, just, curl and jq. Run `just generate` after editing `proto/`; it needs `pb` v0.4.0 and updates the committed generated code. `just check` verifies the committed code is current.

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

The 1.86.1 PECL source applies seven patches in order: the unmerged upstream [#43856](https://github.com/grpc/grpc/pull/43856) thread-local completion queue, [#43858](https://github.com/grpc/grpc/pull/43858) channel watch lock, [#43859](https://github.com/grpc/grpc/pull/43859) root certificate lock, [#43860](https://github.com/grpc/grpc/pull/43860) persistent channel lock, the root `config.m4` part of [#44220](https://github.com/grpc/grpc/pull/44220) for shutdown, and two follow-ups proposed on [Nyholm/grpc `php-zts-1.86.1-v2`](https://github.com/Nyholm/grpc/tree/php-zts-1.86.1-v2), not upstream. Patch 0006 follows #43859 and locks the default roots free at shutdown, and 0007 follows #43860 and avoids throws and PHP allocations under the channel mutex.

On 2026-12-16, 20 cold starts per image at four workers had 4 stock crashes and 0 with five patches, and on 2026-12-17 two batches had 2 stock crashes per 20 starts and 0 patched crashes in 40 starts. This is not a load test.

## Client matrix

`just matrix` runs ten scenarios against both servers: nine shared by Go, PHP extension and HTTP clients, and one Go-only metadata check. It builds the HTTP client without the grpc extension and leaves that image selected; rebuild with `GRPC_EXT=1 docker compose build php-client` for the extension client.

Without the extension, 20 four-worker cold starts had no crashes. `GRPC_CLIENT=http GRPC_EXT=0 THREADS="8 16" CONCURRENCY="50 200" just stress` had no crashes; the four cells had 49–200 deadline-aborted requests at the end of their 30-second runs.

## PHP gRPC server

`php-server/` builds the raw FrankenPHP gRPC fork, uses the generated protobuf messages and dispatches calls directly. PHP 8.5 uses protobuf C extension 5.34.2. Postgres shares tasks across workers.

Each PHP worker boots a Symfony kernel once and reuses its services and database connection. After each call the worker resets services tagged for reset. A masked error recycles the worker and boots a new kernel.

`just matrix` recreates both servers and the HTTP client, checks both clients against both servers, checks service reset and reuse, worker replacement and slow-call recovery, and runs 20 concurrent creates across four PHP workers. It resets the PHP server's tasks table at the start. `just load` resets it at the start and on exit, including failure.

Response headers and trailers are supported: the demo sets `x-served-by` and `x-demo-trailer` on success and error replies.
The module produces the `grpc-status-details-bin` trailer from `error.status_bin` for the BadRequest, ErrorInfo and PreconditionFailure assertions.

Gaps:

- The module has no health service or reflection in raw mode.
- gRPC `UNAVAILABLE` exceptions are masked and recycle the worker because intentional and unexpected cases are not distinguished.
- go.mod still marks errdetails as indirect; run go mod tidy in a follow-up.

See the [module README](https://github.com/Nyholm/frankenphp-grpc/blob/6a850f0b4c062663366cd966a216cf913936c491/README.md#raw-protobuf-spike) for call and worker limits.

## Server load and shutdown

`just load` runs ghz v0.121.0 for 20 seconds per read and write cell at 1, 4 and 8 PHP workers and 50 and 200 concurrency, with a Go control. It also checks recycling, poisoned workers, SIGTERM and saturation.

On 2026-12-17 UTC, the run took 672 seconds and every grid call returned OK. PHP handled 63,879–144,106 reads and 10,136–42,367 writes per cell. Recycling saw 795 worker IDs; the poison check saw 104,189 reads OK and 99 masked Internal calls. The SIGTERM check completed 50 in-flight reads and stopped in 2.403 seconds.
