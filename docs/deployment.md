# DigitalOcean deployment

The hosted server runs on DigitalOcean App Platform, built from `main` so it always runs the released version. The SQLite database lives in a DigitalOcean Space: [Litestream](https://litestream.io) copies every change there within a second, and each new container restores it. This costs about $10 a month (the smallest $5 instance, 512 MB with a shared CPU, and the $5 Spaces subscription, which covers every Space in the account) and needs no database server.

Option B, a Droplet with Docker Compose and PostgreSQL, is kept for reference.

`doctl` may have several saved contexts. Select the intended account explicitly; do not assume the current one is right.

## Option A: App Platform with the database in a Space

### How the data is kept

App Platform gives each container an empty disk and keeps nothing between deploys, and on every deploy it starts the new container before stopping the old one. Litestream does not stop two containers from writing to the same backup, and if they do, the backup may not restore. So each container writes a copy of its own, and `lease.json` in the Space says which container owns the database and which copy (`source`) holds the newest complete data (`api/tasks/replica.py`):

1. A starting container (`scripts/app-platform-start.sh`) writes the lease, waits until the old container has released its copy (up to 60 seconds, or not at all if the old one has stopped), restores the source, applies migrations, and runs the server under Litestream, which writes a new copy. If the old container does not release in time, or the restore fails, the container exits and the deploy fails; it never starts empty when a source exists.
2. Once `litestream sync -wait` confirms the new copy has everything, the lease names it as the source and older copies are deleted. A container that fails before that point loses nothing, since the lease still names the previous source.
3. The old container sees the new lease within 2 seconds and refuses writes with 503 and `Retry-After: 5`. On its next check it waits for Litestream to send everything (`litestream sync -wait`), then marks its copy released. Reads keep working until App Platform stops it.
4. If the new container never comes up, the old one takes the lease back after 3 minutes. A container that finds another one owns the lease before it has served anything exits, and App Platform restarts it into a clean handover.
5. A container that cannot read the lease for 12 seconds refuses writes until it can, so it cannot keep writing while a newcomer takes over.

A deploy therefore refuses writes for a few seconds up to about a minute. The web app retries them from its outbox; the iPhone and Mac apps show the error. Run one instance only. A Spaces outage during a deploy can lose writes that Litestream had not yet sent.

Layout in the Space, under `SPACES_PREFIX` (default `tasks`): `lease.json`, `copies/<container>/` (Litestream's files plus `heartbeat.json`, `confirmed.json` and `released.json`), and `seed/` for uploads. Used uploads stay in `seed/used-<time>.db` until you delete them.

### Set up

1. Create a Space in the same region as the app (`nyc3` for `region: nyc`), with no CDN and file listing restricted. `doctl` cannot create buckets; use the control panel or `aws s3api create-bucket --endpoint-url https://nyc3.digitaloceanspaces.com --bucket NAME`.
2. Create a Spaces key limited to that bucket: `doctl spaces keys create tasks-api --grants 'bucket=NAME;permission=readwrite'`. Keep the secret; it is shown once.
3. Set up Sign in with Apple (see [Apple setup](apple-auth.md)): a key with Sign in with Apple enabled, its key ID, and for the web a Services ID (`com.westley.tasks.web`) whose return URL is `https://YOUR_APP_DOMAIN/auth/apple/callback`. The iPhone app needs only the key and its bundle ID; the server starts once either the web or the app sign-in is configured. The Developer ID Mac app cannot use Sign in with Apple, which Apple allows only in Mac App Store builds.
4. Copy `.do/app.yaml` somewhere outside the repository and fill in the `REPLACE_` values: the bucket name, the Spaces key and secret, the Apple key ID and private key (the whole `.p8`, newlines included), your Apple account for `ALLOWED_APPLE_ACCOUNTS`, and a secret key from `python3 -c 'import secrets; print(secrets.token_urlsafe(48))'`. Optional: `ANTHROPIC_API_KEY` as a secret for Flesh out and voice parsing, and the VAPID and APNs settings from [reminder setup](reminders.md).
5. Create the app: `doctl apps create --spec PRIVATE_SPEC_PATH`. App Platform needs access to the GitHub repository (it asks to install its GitHub app the first time). `PUBLIC_URL` follows the app's address (`${APP_URL}`), including a custom domain once added.
6. Check `https://YOUR_APP_DOMAIN/health`, then sign in.

### Move existing data

To start the hosted server from a database you already have, such as `api/tasks.db` on the Mac that holds your tasks:

```sh
SPACES_BUCKET=NAME SPACES_REGION=nyc3 SPACES_ACCESS_KEY_ID=... SPACES_SECRET_ACCESS_KEY=... \
  api/.venv/bin/python scripts/upload_database.py api/tasks.db
doctl apps create-deployment APP_ID
```

The upload goes to `seed/tasks.db`. The next container starts from it instead of restoring and applies any newer migrations. Once its copy is confirmed, the upload is renamed to `seed/used-<time>.db`. Anything written to the hosted server between the upload and that deploy is lost.

### Restore by hand

Each copy is an ordinary Litestream replica. To get the database out, for example to inspect it or after a mistake, restore the copy named as `source` in `lease.json` (the running container's own copy once it has `confirmed.json`):

```sh
litestream restore -o tasks.db s3://NAME.nyc3.digitaloceanspaces.com/tasks/copies/COPY
```

with `LITESTREAM_ACCESS_KEY_ID` and `LITESTREAM_SECRET_ACCESS_KEY` set to the Spaces key. To put a database back, upload it as above.

### Notes

- The service runs one process with a per-process sign-in rate limiter. `CLIENT_IP_HEADER` is set to [`do-connecting-ip`](https://docs.digitalocean.com/support/where-can-i-find-the-client-ip-address-of-a-request-connecting-to-my-app); after deploying, confirm in the logs that it holds the real client address, or every client shares one limit.
- `AGENT_TASKS_URL` inside the container points the Flesh out agent at its own loopback `/mcp`. The platform terminates TLS.
- The same spec works with PostgreSQL instead of a Space: set `DATABASE_URL` to a Managed PostgreSQL connection string, remove the `SPACES_` settings, and add a `PRE_DEPLOY` job running `alembic upgrade head`. Then more than one instance is safe.

## Option B: Ubuntu Droplet with Docker

Provision a supported Ubuntu Droplet with Docker Compose and point your domain's A/AAAA records at it. Copy the repository to the server. Allow ports 80/443, and restrict SSH to your administration sources. PostgreSQL is not exposed to the internet by the Compose configuration.

```sh
cp .env.example .env
# Edit .env with the real domain, strong secrets, and Apple configuration.
docker compose up -d --build
```

The migration service must succeed before the app starts. Caddy obtains HTTPS certificates and proxies to the app, which trusts the client address Caddy reports (`CLIENT_IP_HEADER` in `compose.yaml`). Do not publish the app's port directly, since a client could then choose its own address. PostgreSQL and Caddy data are persisted in named volumes. Use an alphanumeric database password in the template URL, or percent-encode special characters in a custom `DATABASE_URL`.

```sh
docker compose logs --tail=100 app migrate caddy
curl https://YOUR_DOMAIN/health
```

Set up database backups to separate storage and test restoration. Before updating, make a backup, build the new image, run migrations once, then replace the application. Keep old images available for rollback; do not downgrade a database migration without checking compatibility. Never run `docker compose down -v` on production unless you intend to erase the database.

## Operational behavior

- `/health` checks database connectivity. Configure uptime monitoring against the deployed HTTPS endpoint.
- The API schema (`/api/v1/openapi.json`) and reference page (`/docs`) are public. They describe endpoints only; every resource route still requires a credential.
- The API process removes expired sessions, tokens and sign-in challenges every hour, along with reminder delivery records older than 30 days.
- Request bodies are limited to 100 KB, including chunked requests. Fingerprinted files in `/assets/` are cached permanently, and everything else served to browsers revalidates, so a deploy reaches open and returning browsers without blank pages.
- API and auth responses use `Cache-Control: no-store`. Web sessions are HttpOnly and Secure in production.
- Personal access tokens and sessions are revocable database credentials. Keep the database connection string, Apple key and secret key private.
- The `.env` files, database files, build caches, and native signing material are excluded from Git and Docker build context.
- Use a single custom public origin. Update `PUBLIC_URL`, Apple return URLs, native connection settings, and MCP configuration together when changing domains.
- API schema changes belong in a new Alembic revision. The initial migration is immutable once deployed.

References: [DigitalOcean App Platform specification](https://docs.digitalocean.com/products/app-platform/reference/app-spec/), [container deployments](https://docs.digitalocean.com/products/app-platform/how-to/deploy-from-container-images/).

## Reminders and push

Configure the optional VAPID and APNs environment variables listed in [reminder setup](reminders.md) on the API service. Keep their private keys in encrypted environment variables. The API process runs the durable reminder loop every 15 seconds when a provider is configured. Migrate through revision 0003 before deploying this version.
