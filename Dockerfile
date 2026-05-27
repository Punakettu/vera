# syntax=docker/dockerfile:1.7

ARG PHP_VERSION=8.5

# www-data UID/GID. Default to Alpine's stock 82:82. Override at build time
# (USER_UID/USER_GID) to align with the host user — on Linux this lets the
# container write to bind-mounted host files; on macOS the VFS abstracts
# this away so the defaults work too.
ARG USER_UID=82
ARG USER_GID=82

# ---------------------------------------------------------------------------
# base — shared layers used by every target. nginx + php-fpm supervised
# together so a single container serves the Drupal app on port 8080.
# ---------------------------------------------------------------------------
FROM php:${PHP_VERSION}-fpm-alpine AS base

ARG USER_UID
ARG USER_GID

ENV COMPOSER_HOME=/tmp/composer \
    PATH=/app/vendor/bin:${PATH}

# Rewrite the stock www-data entries to match USER_UID/USER_GID so every
# subsequent chown/USER directive uses the requested ids.
RUN sed -i "s/^www-data:x:82:/www-data:x:${USER_GID}:/" /etc/group \
    && sed -i "s/^www-data:x:82:82:/www-data:x:${USER_UID}:${USER_GID}:/" /etc/passwd

# Runtime packages (system tools + shared libs that PHP extensions link to).
RUN apk add --no-cache \
        bash \
        ca-certificates \
        curl \
        freetype \
        git \
        icu-libs \
        jq \
        libjpeg-turbo \
        libpng \
        libsodium \
        libwebp \
        libavif \
        libxml2 \
        libzip \
        mariadb-client \
        mariadb-connector-c \
        nginx \
        supervisor \
        unzip

# Build PHP extensions in a virtual package so we can drop the toolchain
# afterwards and keep the final image small.
RUN apk add --no-cache --virtual .build-deps \
        $PHPIZE_DEPS \
        freetype-dev \
        icu-dev \
        libjpeg-turbo-dev \
        libpng-dev \
        libwebp-dev \
        libavif-dev \
        libxml2-dev \
        libzip-dev \
        linux-headers \
    && docker-php-ext-configure gd --with-freetype --with-jpeg --with-webp --with-avif \
    && docker-php-ext-install -j"$(nproc)" \
        gd \
        pdo_mysql \
        sockets \
        zip \
    && pecl install apcu redis \
    && docker-php-ext-enable apcu redis \
    && apk del --no-network .build-deps

COPY --from=composer:2 /usr/bin/composer /usr/local/bin/composer

# drush wrapper that walks up from $PWD to the nearest vendor/bin/drush —
# lets `drush ...` work from anywhere under /app without needing PATH tweaks.
COPY --chmod=0755 docker/bin/drush /usr/local/bin/drush

# Background worker that drains the Drupal purge queue (Varnish invalidations)
# in a loop. Supervised by /etc/supervisord.conf alongside php-fpm and nginx.
COPY --chmod=0755 docker/bin/purge-queue-worker /usr/local/bin/purge-queue-worker

# Drush global config: pass --skip-ssl to MariaDB cli invocations so local
# environments without a valid TLS cert don't choke on sql commands.
COPY docker/drush/drush.yml /etc/drush/drush.yml

# php-fpm + php ini tuning live in docker/php/. The pool listens on
# 127.0.0.1:9000 and pipes worker output to fd 2 so supervisor can stream
# logs to `docker logs`.
COPY docker/php/php-fpm.d/ /usr/local/etc/php-fpm.d/
COPY docker/php/conf.d/ /usr/local/etc/php/conf.d/

# nginx: listen on 8080 (matches traefik loadbalancer.server.port=8080)
# and serve the Drupal webroot at /app/web. Config lives in docker/nginx/
# and logs straight to stdout/stderr — see access_log/error_log in nginx.conf.
# Alpine's nginx package puts vhosts under /etc/nginx/http.d/ — wipe its
# default site. The whole process tree (supervisord, nginx, php-fpm) runs as
# www-data, so chown every runtime dir those daemons write to.
RUN rm -f /etc/nginx/http.d/default.conf /etc/nginx/conf.d/default.conf \
    && mkdir -p /app /var/lib/nginx/tmp /var/log/nginx \
                /run/nginx /run/php /run/supervisor \
    && chown -R www-data:www-data /app /var/lib/nginx /var/log/nginx \
                                  /run/nginx /run/php /run/supervisor

COPY docker/nginx/nginx.conf /etc/nginx/nginx.conf
COPY docker/nginx/conf.d/ /etc/nginx/conf.d/

COPY <<'SUPERVISOR' /etc/supervisord.conf
[supervisord]
nodaemon=true
logfile=/dev/null
logfile_maxbytes=0
pidfile=/run/supervisor/supervisord.pid

[program:php-fpm]
command=php-fpm
autostart=true
autorestart=true
stdout_logfile=/dev/stdout
stdout_logfile_maxbytes=0
stderr_logfile=/dev/stderr
stderr_logfile_maxbytes=0

[program:nginx]
command=nginx
autostart=true
autorestart=true
stdout_logfile=/dev/stdout
stdout_logfile_maxbytes=0
stderr_logfile=/dev/stderr
stderr_logfile_maxbytes=0

[program:purge-queue-worker]
command=purge-queue-worker
autostart=true
autorestart=true
stdout_logfile=/dev/stdout
stdout_logfile_maxbytes=0
stderr_logfile=/dev/stderr
stderr_logfile_maxbytes=0
SUPERVISOR

WORKDIR /app

EXPOSE 8080

USER www-data

CMD ["supervisord", "-c", "/etc/supervisord.conf"]

# ---------------------------------------------------------------------------
# dev — adds developer tooling and on-demand Xdebug (XDEBUG_ENABLE=true).
# ---------------------------------------------------------------------------
FROM base AS dev

USER root

RUN apk add --no-cache \
        bash-completion \
        less \
        rsync \
        vim \
    && apk add --no-cache --virtual .xdebug-deps $PHPIZE_DEPS linux-headers \
    && pecl install xdebug \
    && apk del --no-network .xdebug-deps \
    && mkdir -p /usr/local/etc/php/xdebug-available

COPY docker/php/dev/zz-dev.ini /usr/local/etc/php/conf.d/zz-dev.ini

# Staged in xdebug-available/ and symlinked into conf.d at container start
# only when XDEBUG_ENABLE=true, so the extension can be toggled per shell.
COPY docker/php/dev/xdebug.ini /usr/local/etc/php/xdebug-available/xdebug.ini

COPY <<'ENTRY' /usr/local/bin/docker-entrypoint
#!/usr/bin/env bash
set -e

if [ "${XDEBUG_ENABLE}" = "true" ]; then
    ln -sf /usr/local/etc/php/xdebug-available/xdebug.ini \
        /usr/local/etc/php/conf.d/zz-xdebug.ini
else
    rm -f /usr/local/etc/php/conf.d/zz-xdebug.ini
fi

exec "$@"
ENTRY

RUN chmod +x /usr/local/bin/docker-entrypoint \
    && chown www-data:www-data /usr/local/etc/php/conf.d

USER www-data

ENTRYPOINT ["/usr/local/bin/docker-entrypoint"]
CMD ["supervisord", "-c", "/etc/supervisord.conf"]

# ---------------------------------------------------------------------------
# build — installs composer dependencies and runs the drupal scaffold, then
# hands a fully populated /app to the prod stage. Unlike local dev (which
# bind-mounts the source), the image must contain code + vendor, so we copy
# the build context and let composer regenerate the gitignored bits
# (vendor/, web/core, contrib, recipes, scaffolded web/*.php).
# ---------------------------------------------------------------------------
FROM base AS build

USER root

COPY . /app

# --no-dev keeps phpunit/phpstan/phpcs out of the runtime image; drush now
# lives under "require" so it survives. Scripts run so core-composer-scaffold
# generates index.php et al — do NOT add --no-scripts.
RUN composer install --no-dev --no-interaction --optimize-autoloader --prefer-dist \
    && chown -R www-data:www-data /app

# ---------------------------------------------------------------------------
# prod — runtime image with code baked in. FROM base (not dev) so it inherits
# the stock 82:82 www-data ids, the supervisord CMD and WORKDIR /app, with no
# Xdebug or dev tooling.
# ---------------------------------------------------------------------------
FROM base AS prod

COPY --from=build --chown=www-data:www-data /app /app

USER www-data
