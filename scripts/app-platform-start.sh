#!/bin/sh
# Starts the API in its container. Arguments are the server command, such as uvicorn and its options.
#
# With SPACES_BUCKET set (DigitalOcean App Platform), the SQLite database lives in a Space: take it over from
# the previous container and apply migrations (api/tasks/replica.py), then run the server under Litestream,
# which copies every change to the Space and stops the container if the server exits. See docs/deployment.md.
set -eu

if [ -z "${SPACES_BUCKET:-}" ]; then
  exec "$@"
fi

cd /app/api
# Prints only the path of Litestream's configuration; everything else goes to standard error.
config=$(python -m tasks.replica boot)
# Litestream runs the server itself, so the server's arguments become one command line.
exec litestream replicate -config "$config" -exec "$*"
