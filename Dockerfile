# The web app
FROM --platform=$BUILDPLATFORM node:22-alpine AS frontend
WORKDIR /app/frontend
COPY frontend/package.json frontend/package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY frontend/ ./
RUN npm run build

# Compile on the builder's native architecture and link on the target
FROM --platform=$BUILDPLATFORM 84codes/crystal:latest-alpine AS compile
WORKDIR /app

RUN apk add --no-cache \
    ca-certificates git gmp-dev openssl-dev pcre2-dev sqlite-dev yaml-dev zlib-dev

COPY shard.yml shard.lock ./
RUN shards install --production --frozen --skip-postinstall --skip-executables

COPY src/ src/

ARG TARGETARCH
RUN case "$TARGETARCH" in \
        amd64) target=x86_64-alpine-linux-musl ;; \
        arm64) target=aarch64-alpine-linux-musl ;; \
        *) printf 'Unsupported build architecture %s\n' "$TARGETARCH" >&2; exit 1 ;; \
    esac \
    && mkdir -p bin \
    && crystal build src/app.cr \
        --target "$target" --cross-compile --release --static --no-debug --threads=2 \
        -o /app/bin/matter-manager > /app/bin/link.sh

# libxcrypt, to check the server's password hashes. Alpine doesn't package it, and
# musl's crypt can't read yescrypt, the default on Debian, Ubuntu and Raspberry Pi OS
FROM 84codes/crystal:latest-alpine AS xcrypt
ARG XCRYPT_VERSION=4.5.2
ARG XCRYPT_SHA256=71513a31c01a428bccd5367a32fd95f115d6dac50fb5b60c779d5c7942aec071
WORKDIR /build
RUN apk add --no-cache build-base linux-headers perl xz \
    && wget -q "https://github.com/besser82/libxcrypt/releases/download/v${XCRYPT_VERSION}/libxcrypt-${XCRYPT_VERSION}.tar.xz" \
    && echo "${XCRYPT_SHA256}  libxcrypt-${XCRYPT_VERSION}.tar.xz" | sha256sum -c - \
    && tar xf "libxcrypt-${XCRYPT_VERSION}.tar.xz" \
    && cd "libxcrypt-${XCRYPT_VERSION}" \
    && ./configure --prefix=/opt/xcrypt --enable-static --disable-shared \
        --enable-hashes=strong,glibc --enable-obsolete-api=no --disable-werror \
    && make -j"$(nproc)" \
    && make install

FROM 84codes/crystal:latest-alpine AS link
WORKDIR /app

RUN apk add --no-cache \
    ca-certificates gmp-dev gmp-static openssl-dev openssl-libs-static \
    pcre2-dev pcre2-static sqlite-dev sqlite-static tzdata yaml-dev yaml-static zlib-dev zlib-static

# in place of musl's empty libcrypt.a
COPY --from=xcrypt /opt/xcrypt/lib/libcrypt.a /usr/lib/libcrypt.a
COPY shard.yml shard.lock ./
COPY --from=compile /app/lib/ lib/
COPY --from=compile /app/bin/ bin/
COPY src/ src/
# the OpenAPI document and MCP tool descriptions come from the code's doc comments
RUN /bin/sh bin/link.sh \
    && bin/matter-manager --version \
    && bin/matter-manager --docs --file=openapi.yml \
    && bin/matter-manager --mcp=mcp.yml

# The docker CLI and compose plugin, the manager runs bridges with docker compose
FROM docker:cli AS docker

FROM alpine:3.23
WORKDIR /app

RUN apk add --no-cache ca-certificates git tzdata zip unzip \
    && addgroup -g 10001 manager \
    && adduser -D -H -u 10001 -G manager -s /sbin/nologin manager

COPY --from=docker /usr/local/bin/docker /usr/local/bin/docker
COPY --from=docker /usr/local/libexec/docker/cli-plugins/docker-compose /usr/local/libexec/docker/cli-plugins/docker-compose
COPY --from=link /app/bin/matter-manager /usr/local/bin/matter-manager
COPY --from=link /app/openapi.yml /app/mcp.yml /app/
COPY --from=frontend /app/www /app/www
COPY cards/ /app/cards/
COPY docs/ /app/docs/

ENV SG_ENV=production \
    SG_SERVER_HOST=0.0.0.0 \
    SG_SERVER_PORT=8540 \
    MANAGER_HOME=/opt/matter-manager \
    HOME=/tmp \
    DOCKER_CONFIG=/tmp/.docker

USER 10001:10001
EXPOSE 8540/tcp
# checked every 2 seconds while starting, so installs and upgrades see it ready sooner
HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --start-interval=2s CMD ["sh", "-c", "matter-manager -c http://127.0.0.1:${SG_SERVER_PORT}/api/health"]
ENTRYPOINT ["matter-manager"]
