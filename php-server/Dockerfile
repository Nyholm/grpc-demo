FROM dunglas/frankenphp:1.14.1-builder-php8.5 AS build
COPY --from=caddy:2.11.9-builder /usr/bin/xcaddy /usr/bin/xcaddy
RUN CGO_ENABLED=1 CGO_CFLAGS="$(php-config --includes)" \
    CGO_LDFLAGS="$(php-config --ldflags) $(php-config --libs)" \
    xcaddy build v2.11.9 --output /usr/local/bin/frankenphp-grpc \
      --with github.com/dunglas/frankenphp@v1.14.1 \
      --with github.com/dunglas/frankenphp/caddy@v1.14.1 \
      --with github.com/dunglas/frankenphp-grpc=github.com/Nyholm/frankenphp-grpc@6a850f0b4c062663366cd966a216cf913936c491

FROM dunglas/frankenphp:1.14.1-php8.5
ENV APP_ENV=prod
RUN install-php-extensions pdo_pgsql sockets zip bcmath protobuf-5.34.2
COPY --from=build /usr/local/bin/frankenphp-grpc /usr/local/bin/frankenphp
COPY --from=composer:2.11.4 /usr/bin/composer /usr/bin/composer
WORKDIR /app
COPY php-server/composer.json php-server/composer.lock /app/
RUN composer install --no-dev --no-interaction --prefer-dist --optimize-autoloader
COPY php-server/gen /app/gen
COPY php-server/worker.php php-server/src.php php-server/Kernel.php /app/
COPY php-server/Caddyfile /etc/frankenphp/Caddyfile
