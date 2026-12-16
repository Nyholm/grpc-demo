# gRPC client demo

An in-memory Go reference server and a FrankenPHP worker using the official PHP gRPC extension. This is a local demo without TLS or authentication. The server loses its tasks on restart.

Requires Docker Compose, just, curl and jq.

```sh
just install
just run
just smoke
just stress
```

The HTTP API listens on `localhost:8087`. Create a task with `POST /tasks`, get one with `GET /tasks/{id}`, list with `GET /tasks?page_size=1&page_token=...`, and complete with `POST /tasks/{id}/complete`. JSON follows protobuf JSON mapping, so `payload` is base64 and `tags` is an array of strings.

`GRPC_CLIENT=ext` selects the PECL extension. `GRPC_CLIENT=http` selects an unimplemented placeholder. `WORKERS` controls the number of FrankenPHP worker threads; one additional non-worker PHP thread is configured. Each worker reuses its channel across requests.

`just stress` runs oha against one task for 30 seconds at 50 and 200 connections, with 1, 4, 8 and 16 workers. It saves JSON and container logs under `/tmp/opencode/grpc-demo-stress` by default. It reports container state and a post-run responsiveness probe. The test can crash or hang the client due to upstream gRPC ZTS issues.
