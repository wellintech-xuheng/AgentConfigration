# base image
FROM node:22.22.1-bookworm-slim@sha256:4f77a690f2f8946ab16fe1e791a3ac0667ae1c3575c3e4d0d4589e9ed5bfaf3d AS base
LABEL maintainer="takatost@gmail.com"

# if you located in China, you can use aliyun mirror to speed up
# RUN sed -i 's/dl-cdn.alpinelinux.org/mirrors.aliyun.com/g' /etc/apk/repositories

# if you located in China, you can use taobao registry to speed up
# RUN npm config set registry https://registry.npmmirror.com

RUN apt-get update \
    && apt-get install --yes --no-install-recommends tzdata \
    && rm -rf /var/lib/apt/lists/*
RUN corepack enable
ENV PNPM_HOME="/pnpm"
ENV PATH="$PNPM_HOME:$PATH"
ARG NEXT_PUBLIC_BASE_PATH=""
ENV NEXT_PUBLIC_BASE_PATH="$NEXT_PUBLIC_BASE_PATH"


# install packages
FROM base AS packages

WORKDIR /app

# Docker Desktop and restricted corporate networks can be much slower than a
# host-side pnpm cache. Keep dependency resolution deterministic while allowing
# individual registry requests enough time to complete and retry transient
# failures.
ENV pnpm_config_fetch_timeout=600000
ENV pnpm_config_fetch_retries=5
ENV pnpm_config_fetch_retry_maxtimeout=120000
ENV pnpm_config_network_concurrency=8
ENV pnpm_config_store_dir=/pnpm/store

COPY package.json pnpm-lock.yaml pnpm-workspace.yaml lint.config.ts /app/
COPY web/package.json /app/web/
COPY e2e/package.json /app/e2e/
COPY sdks/nodejs-client/package.json /app/sdks/nodejs-client/
COPY packages /app/packages

# Use packageManager from package.json. A bounded retry tolerates transient
# registry resets but still fails closed when the package manager cannot be
# installed deterministically.
RUN installed=0; for attempt in 1 2 3 4 5; do \
      if corepack install; then installed=1; break; fi; \
      sleep 5; \
    done; \
    test "$installed" = 1

# Install workspace dependencies for the Docker build environment. The cache
# mount survives an interrupted build, while the explicit CLI check prevents a
# partially materialized pnpm layer from being accepted as a valid dependency
# stage.
RUN --mount=type=cache,id=dify-commercial-pnpm-v2,target=/pnpm/store \
    --mount=type=cache,id=dify-commercial-root-node-modules-v1,target=/app/node_modules \
    --mount=type=cache,id=dify-commercial-web-node-modules-v1,target=/app/web/node_modules \
    pnpm install --frozen-lockfile --ignore-scripts \
    && pnpm exec vp --version

# Build resources on the exact dependency filesystem that passed the CLI
# execution check. Copying pnpm's virtual store through a separate Docker stage
# can lose hardlink targets on Docker Desktop and leave valid-looking shims that
# fail only when the build starts.
FROM packages AS builder
WORKDIR /app
# All shared workspace packages were copied before dependency installation.
# Overlay only the Web source here so the host workspace can never replace the
# validated Linux root node_modules tree with Windows pnpm links.
COPY web /app/web

WORKDIR /app/web
ENV NODE_OPTIONS="--max-old-space-size=8192"
ENV pnpm_config_verify_deps_before_run=false
ENV NEXT_TELEMETRY_DISABLED=1
RUN --mount=type=cache,id=dify-commercial-root-node-modules-v1,target=/app/node_modules \
    --mount=type=cache,id=dify-commercial-web-node-modules-v1,target=/app/web/node_modules \
    pnpm --dir /app/packages/dev-proxy build
RUN --mount=type=cache,id=dify-commercial-root-node-modules-v1,target=/app/node_modules \
    --mount=type=cache,id=dify-commercial-web-node-modules-v1,target=/app/web/node_modules \
    pnpm type-check
RUN --mount=type=cache,id=dify-commercial-root-node-modules-v1,target=/app/node_modules \
    --mount=type=cache,id=dify-commercial-web-node-modules-v1,target=/app/web/node_modules \
    --mount=type=cache,id=dify-commercial-web-next-cache-v1,target=/app/web/.next/cache \
    pnpm build


# production stage
FROM base AS production

ENV NODE_ENV=production
ENV DEPLOY_ENV=PRODUCTION
ENV CONSOLE_API_URL=http://127.0.0.1:5001
ENV APP_API_URL=http://127.0.0.1:5001
ENV MARKETPLACE_API_URL=http://127.0.0.1:9
ENV MARKETPLACE_URL=http://127.0.0.1:9
ENV COMMERCIAL_OFFLINE_MODE=true
ENV PORT=3000
ENV NEXT_TELEMETRY_DISABLED=1

# set timezone
ENV TZ=UTC
RUN ln -snf /usr/share/zoneinfo/${TZ} /etc/localtime \
    && echo ${TZ} > /etc/timezone

# Create non-root user
ARG dify_uid=1001
RUN groupadd --system --gid ${dify_uid} dify && \
    useradd --system --uid ${dify_uid} --gid dify --shell /usr/sbin/nologin --home-dir /home/dify --create-home dify && \
    mkdir /app && \
    chown -R dify:dify /app


WORKDIR /app

COPY --from=builder --chown=dify:dify /app/web/public ./targets/next/web/public
COPY --from=builder --chown=dify:dify /app/web/.next/standalone ./targets/next/
COPY --from=builder --chown=dify:dify /app/web/.next/static ./targets/next/web/.next/static

COPY --chown=dify:dify --chmod=755 web/docker/entrypoint.sh ./entrypoint.sh

ARG COMMIT_SHA
ENV COMMIT_SHA=${COMMIT_SHA}

USER dify
EXPOSE 3000
ENTRYPOINT ["/bin/sh", "./entrypoint.sh"]
