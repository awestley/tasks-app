FROM node:24-bookworm-slim AS web
WORKDIR /build/web
COPY web/package*.json ./
COPY web/vendor ./vendor
RUN npm ci
COPY web/ ./
RUN npm run build

FROM ghcr.io/astral-sh/uv:0.9.5 AS uv

# Litestream keeps the SQLite database in a DigitalOcean Space on App Platform (docs/deployment.md).
FROM debian:bookworm-slim AS litestream
ARG TARGETARCH
ARG LITESTREAM_VERSION=0.5.19
ADD https://github.com/benbjohnson/litestream/releases/download/v${LITESTREAM_VERSION}/litestream-${LITESTREAM_VERSION}-linux-x86_64.tar.gz /tmp/litestream-amd64.tar.gz
ADD https://github.com/benbjohnson/litestream/releases/download/v${LITESTREAM_VERSION}/litestream-${LITESTREAM_VERSION}-linux-arm64.tar.gz /tmp/litestream-arm64.tar.gz
RUN echo "35d6df14ea5462e442a56f819318a6fd305ae7d9f8a5d9b71b27662124c2ec87  /tmp/litestream-amd64.tar.gz" | sha256sum -c - \
 && echo "031b0929c903a52b3a90177f16c168b837bd01978027237806fdca88bbd970f9  /tmp/litestream-arm64.tar.gz" | sha256sum -c - \
 && tar -xzf /tmp/litestream-${TARGETARCH:-amd64}.tar.gz -C /usr/local/bin litestream

FROM python:3.12-slim-bookworm
COPY --from=uv /uv /usr/local/bin/uv
COPY --from=litestream /usr/local/bin/litestream /usr/local/bin/litestream
# tini passes SIGTERM on while start.sh runs and reaps child processes once Litestream runs the server.
RUN apt-get update && apt-get install -y --no-install-recommends tini && rm -rf /var/lib/apt/lists/*
WORKDIR /app/api
COPY api/pyproject.toml api/uv.lock ./
RUN uv sync --frozen --no-dev
COPY api/ ./
COPY --from=web /build/web/dist /app/web/dist
COPY scripts/app-platform-start.sh /app/start.sh
RUN useradd --create-home --uid 10001 tasks && mkdir /data && chown -R tasks:tasks /app /data
USER tasks
# The Flesh out agent reaches this server's own /mcp over loopback.
ENV PATH="/app/api/.venv/bin:$PATH" STATIC_DIRECTORY=/app/web/dist AGENT_TASKS_URL=http://127.0.0.1:8080
EXPOSE 8080
# With SPACES_BUCKET set, start.sh restores the database from the Space and runs the command under Litestream.
# Otherwise it runs the command as given, as Docker Compose does with PostgreSQL.
ENTRYPOINT ["/usr/bin/tini", "--", "/app/start.sh"]
CMD ["uvicorn", "tasks.main:app", "--host", "0.0.0.0", "--port", "8080", "--proxy-headers", "--timeout-graceful-shutdown", "5"]
