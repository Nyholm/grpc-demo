FROM bufbuild/buf:1 AS buf
FROM golang:1.25-bookworm AS build
COPY --from=buf /usr/local/bin/buf /usr/local/bin/buf
WORKDIR /src
COPY buf.yaml /src/buf.yaml
COPY proto /src/proto
COPY go /src/go
RUN printf 'version: v2\nplugins:\n  - remote: buf.build/protocolbuffers/go:v1.36.6\n    out: go/gen\n    opt: paths=source_relative\n  - remote: buf.build/grpc/go:v1.5.1\n    out: go/gen\n    opt: paths=source_relative\n' > /tmp/buf.gen.yaml && buf generate --template /tmp/buf.gen.yaml
WORKDIR /src/go
RUN go mod tidy && CGO_ENABLED=0 go build -o /out/server ./cmd/server && CGO_ENABLED=0 go build -o /out/client ./cmd/client
FROM debian:bookworm-slim
COPY --from=build /out/server /usr/local/bin/server
COPY --from=build /out/client /usr/local/bin/client
ENTRYPOINT ["server"]
