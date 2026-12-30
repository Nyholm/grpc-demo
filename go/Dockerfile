FROM golang:1.25.8-bookworm AS build
WORKDIR /src/go
COPY go /src/go
RUN CGO_ENABLED=0 go build -mod=readonly -o /out/server ./cmd/server && CGO_ENABLED=0 go build -mod=readonly -o /out/client ./cmd/client
FROM debian:bookworm-20261123-slim
COPY --from=build /out/server /usr/local/bin/server
COPY --from=build /out/client /usr/local/bin/client
ENTRYPOINT ["server"]
