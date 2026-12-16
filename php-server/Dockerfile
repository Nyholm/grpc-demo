FROM dunglas/frankenphp:1.14.1-builder-php8.5 AS build
COPY --from=caddy:2.11.9-builder /usr/bin/xcaddy /usr/bin/xcaddy
COPY --from=grpcmodule . /src
RUN CGO_ENABLED=1 CGO_CFLAGS="$(php-config --includes)" \
    CGO_LDFLAGS="$(php-config --ldflags) $(php-config --libs)" \
    xcaddy build v2.11.9 --output /usr/local/bin/frankenphp-grpc \
      --with github.com/dunglas/frankenphp@v1.14.1 \
      --with github.com/dunglas/frankenphp/caddy@v1.14.1 \
      --with github.com/dunglas/frankenphp-grpc=/src # After push, replace /src with github.com/Nyholm/frankenphp-grpc@5a2f98a31e91739da930bbed01f64f74e9cac88b
RUN go install github.com/roadrunner-server/grpc/protoc_plugins/v5/protoc-gen-php-grpc@6da12768e66ff9b6273eb1f76c1fe8b2f5d6fd35

FROM bufbuild/buf:1.76.0 AS generate
COPY --from=build /root/go/bin/protoc-gen-php-grpc /usr/local/bin/protoc-gen-php-grpc
WORKDIR /src
COPY buf.yaml /src/buf.yaml
COPY proto /src/proto
RUN printf 'version: v2\nplugins:\n  - remote: buf.build/protocolbuffers/php:v29.3\n    out: gen\n  - local: protoc-gen-php-grpc\n    out: gen\n' > /tmp/buf.gen.yaml && buf generate --template /tmp/buf.gen.yaml

FROM dunglas/frankenphp:1.14.1-php8.5
RUN install-php-extensions pdo_sqlite sockets zip bcmath protobuf-5.34.2
COPY --from=build /usr/local/bin/frankenphp-grpc /usr/local/bin/frankenphp
COPY --from=composer:2.11.4 /usr/bin/composer /usr/bin/composer
WORKDIR /app
COPY php-server/composer.json php-server/composer.lock /app/
RUN composer install --no-dev --no-interaction --prefer-dist --optimize-autoloader
COPY --from=generate /src/gen /app/gen
COPY php-server/worker.php php-server/src.php /app/
COPY php-server/Caddyfile /etc/frankenphp/Caddyfile
