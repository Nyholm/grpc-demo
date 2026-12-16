FROM bufbuild/buf:1 AS generate
WORKDIR /src
COPY buf.yaml /src/buf.yaml
COPY proto /src/proto
RUN printf 'version: v2\nplugins:\n  - remote: buf.build/protocolbuffers/php:v29.3\n    out: gen\n  - remote: buf.build/grpc/php:v1.69.0\n    out: gen\n' > /tmp/buf.gen.yaml && buf generate --template /tmp/buf.gen.yaml

FROM dunglas/frankenphp:1-php8.5
COPY --from=generate /src/gen /app/gen
RUN install-php-extensions grpc-1.86.1
RUN install-php-extensions zip
RUN install-php-extensions bcmath
COPY --from=composer:2 /usr/bin/composer /usr/bin/composer
WORKDIR /app
COPY php-client/composer.json /app/composer.json
RUN composer install --no-dev --no-interaction --prefer-dist --optimize-autoloader
COPY php-client/src /app/src
COPY php-client/public /app/public
COPY php-client/Caddyfile /etc/frankenphp/Caddyfile
