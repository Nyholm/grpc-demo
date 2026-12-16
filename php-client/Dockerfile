FROM bufbuild/buf:1.76.0 AS generate
WORKDIR /src
COPY buf.yaml /src/buf.yaml
COPY proto /src/proto
RUN printf 'version: v2\nplugins:\n  - remote: buf.build/protocolbuffers/php:v29.3\n    out: gen\n  - remote: buf.build/grpc/php:v1.69.0\n    out: gen\n' > /tmp/buf.gen.yaml && buf generate --template /tmp/buf.gen.yaml

FROM dunglas/frankenphp:1.14.1-php8.5
COPY --from=generate /src/gen /app/gen
ARG GRPC_PATCHED=0
ARG GRPC_EXT=1
COPY php-client/patches /tmp/grpc-patches
RUN if [ "$GRPC_EXT" = 0 ]; then \
        :; \
    elif [ "$GRPC_PATCHED" = 1 ]; then \
        timeout 120s apt-get update && timeout 120s apt-get install -y --no-install-recommends zlib1g-dev && \
        cd /tmp && timeout 120s pecl download grpc-1.86.1 && \
        tar -xzf grpc-1.86.1.tgz && cd /tmp/grpc-1.86.1 && \
        for p in /tmp/grpc-patches/*.patch; do patch -p1 < "$p" || exit 1; done && \
        phpize && ./configure && make -j8 && make install && docker-php-ext-enable grpc && \
        apt-get purge -y zlib1g-dev && rm -rf /var/lib/apt/lists/*; \
    else \
        install-php-extensions grpc-1.86.1; \
    fi && rm -rf /tmp/grpc-1.86.1 /tmp/grpc-1.86.1.tgz /tmp/grpc-patches
RUN install-php-extensions zip
RUN install-php-extensions bcmath
COPY --from=composer:2.11.4 /usr/bin/composer /usr/bin/composer
WORKDIR /app
COPY php-client/composer.json php-client/composer.lock /app/
RUN composer install --no-dev --no-interaction --prefer-dist --optimize-autoloader
COPY php-client/src /app/src
COPY php-client/public /app/public
COPY php-client/Caddyfile /etc/frankenphp/Caddyfile
