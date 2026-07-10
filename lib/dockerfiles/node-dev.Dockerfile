# Shared Dockerfile for local development with hot-reload
#
# Used by devstack service for all Node.js apps (APIs and frontends)
# Behavior controlled via build args:
#   - PORT: The port to expose (default: 3000)
#   - DEV_ARGS: Additional args for dev command (e.g., "--host 0.0.0.0" for Vite)
#
# Features:
#   - Hot-reload via volume mount (source code mounted at runtime)
#   - All files owned by node:node (UID/GID 1000) for local dev compatibility
#
# REBUILD WHEN:
#   - package.json changes
#   - pnpm-lock.yaml changes
#   - .npmrc changes
#
# NO REBUILD NEEDED FOR:
#   - Source code changes - hot-reloaded via volume mount
#   - Config changes - mounted via volume
#   - Environment changes (.env) - mounted via volume
#
FROM node:24-alpine

# Install system deps as root and disable corepack
RUN apk add --no-cache bash && corepack disable && npm install -g pnpm

# Prevent pnpm from self-managing versions via .tools/ when it sees a
# packageManager field in package.json. Without this, pnpm tries to download
# the specified version (e.g. pnpm@11.0.0-dev.1005) which fails in parallel builds.
ENV npm_config_manage_package_manager_versions=false

# node:22-alpine has user 'node' with UID/GID 1000 (matches typical local user)
# Switch to node user BEFORE installing deps so all files are owned correctly
RUN mkdir -p /app && chown node:node /app
WORKDIR /app
USER node

# Pre-create .svelte-kit so anonymous volume inherits node:node ownership
RUN mkdir -p /app/.svelte-kit

ARG NPM_TOKEN
ENV NPM_TOKEN=${NPM_TOKEN}

COPY --chown=node:node package.json pnpm-lock.yaml .npmrc* ./

# Run pnpm install as node user with BuildKit cache for shared pnpm store
RUN --mount=type=cache,id=pnpm,target=/home/node/.local/share/pnpm,uid=1000,gid=1000 \
    pnpm install --frozen-lockfile --ignore-scripts

ENV NPM_TOKEN=

ARG PORT=3000
EXPOSE ${PORT}

# Frontend needs --host 0.0.0.0 for Vite, APIs pass empty string
ARG DEV_ARGS=""
ENV DEV_ARGS=${DEV_ARGS}

CMD ["sh", "-c", "mkdir -p /app/.svelte-kit && exec pnpm run dev $DEV_ARGS"]
