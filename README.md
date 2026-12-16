# gRPC client demo

An in-memory Go reference server and a FrankenPHP worker using the official PHP gRPC extension. This is a local demo without TLS or authentication. The server loses its tasks on restart.

Requires Docker Compose, just, curl and jq.

```sh
just install
just run
just smoke
just stress
```

To bump image pins, edit their version tags and run `just update` to pull and rebuild them.
Bumping a pinned dependency also needs `composer update` or `go mod tidy`.

The HTTP API listens on `localhost:8087`. Create a task with `POST /tasks`, get one with `GET /tasks/{id}`, list with `GET /tasks?page_size=1&page_token=...`, and complete with `POST /tasks/{id}/complete`. JSON follows protobuf JSON mapping, so `payload` is base64 and `tags` is an array of strings.

`GRPC_CLIENT=ext` selects the PECL extension. `GRPC_CLIENT=http` selects an unimplemented placeholder. `WORKERS` controls the number of FrankenPHP worker threads; one additional non-worker PHP thread is configured. Each worker reuses its channel across requests.

`just stress` runs oha against one task for 30 seconds at 50 and 200 connections, with 1, 4, 8 and 16 workers. Set `THREADS=4 CONCURRENCY=200` to run one cell. It saves JSON and container logs under `/tmp/opencode/grpc-demo-stress` by default. It reports container state and a post-run responsiveness probe. The test can crash or hang the client due to upstream gRPC ZTS issues.
It exits non-zero if any cell fails; the stock image is expected to fail at 8 and 16 workers and can also crash when starting 4 workers.

## Patched grpc

Run `just patched-install`, `just patched-run` and `just patched-stress` to build and test the patched extension. To return to stock, run `just install` and `just run`.

The 1.86.1 PECL source applies these unmerged upstream patches in order: [#43856](https://github.com/grpc/grpc/pull/43856) thread-local completion queue, [#43858](https://github.com/grpc/grpc/pull/43858) channel watch lock, [#43859](https://github.com/grpc/grpc/pull/43859) root certificate lock, [#43860](https://github.com/grpc/grpc/pull/43860) persistent channel lock, and the root `config.m4` part of [#44220](https://github.com/grpc/grpc/pull/44220) for shutdown. The `php-zts-1.86.1` fork branch holds the upstream patches on fork master, not on the 1.86.1 tag.
