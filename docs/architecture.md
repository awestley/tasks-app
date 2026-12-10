# Architecture

```mermaid
flowchart LR
    Web[React web app] --> API[FastAPI REST API]
    Apple[macOS and iOS apps: the web app in a web view] --> Web
    Apple --> API
    AI[MCP client] --> MCP[MCP stdio or HTTP]
    MCP --> API
    API --> DB[(PostgreSQL)]
    API --> Auth[Sign in with Apple]
```

The server is the source of truth for authorization, validation, recurrence, and conflict detection. The browser, native apps, and MCP tools all use the same API. Task updates compare the expected version in an atomic database statement; successful writes increment it. A recurring successor is created in the same transaction as completion. Checklists are ordered JSON arrays on tasks and share the parent task version. Completion checks every item; recurring successors copy the list with unchecked items. Browser state refreshes after mutation, on focus, and at a 30-second interval. The apps show the web app, and refresh their own copy for Spotlight, the badge and alarms on activation, on a background push and when the page reports a change.

Authentication has two layers. Apple verifies identity during sign-in; the server then creates an opaque database session. Web sessions use HttpOnly cookies, `__Host-` prefixed in production, with Origin validation on writes. Native sessions are bearer credentials held in Keychain. Every client asks `/auth/config` which sign-in methods the server offers. Development servers also offer a local workspace sign-in, restricted to requests from the same computer. [Authentication design](authentication.md) covers flows, decisions and threats. Integration tokens use the same lookup and ownership enforcement but cannot manage other credentials or delete the account. HTTP MCP requires a bearer credential at the boundary and forwards it to the API for every tool call. Each user-owned query is scoped to the credential's user ID. Inside the Personal Command shell, the shell signs people in instead, and the API verifies the shell's tokens.

The deployment image serves the compiled React assets, REST endpoints, and HTTP MCP. PostgreSQL is external on App Platform and an internal Compose service on a Droplet. Alembic runs before application deployment. Development startup also applies migrations, backing up and adopting the original unversioned SQLite schema when it matches the known initial schema. Production rejects local demo login and unsafe secret, URL, and database defaults.

Source map:

- `api/tasks/auth.py`: Apple challenges, code exchange, token validation, credentials, local development sign-in, revocation.
- `api/tasks/main.py`: resource routes, ownership checks, atomic writes, recurrence, HTTP MCP mount, static files.
- `api/tasks/db.py`, `schemas.py`: persistence and validated contracts.
- `api/tasks/mcp_server.py`: official SDK tools and API adapter.
- `api/tasks/links.py`, `refs.py`: links to other apps' items by `pc://` reference.
- `api/tasks/contract.py`, `events.py`, `search.py`: the Personal Command app contract: manifest, resolve, search, references (including stored links) and the live event stream.
- `api/tasks/agent.py`: the Flesh out agent, an MCP client of this server and of configured servers such as Notebook.
- `api/tasks/conversations.py`: deep think conversations (plan, unstick, daily check-in). Each turn runs the same agent machinery with a fixed set of this server's tools, ends with a structured reply, keeps the plan as a plan draft, and records every direct change with the task before and after so it can be undone.
- `web/docs`, `web/src/docs.ts`: API reference page at `/docs`, a bundled Swagger UI reading `/api/v1/openapi.json`.
- `web/src`: React app, API client, responsive styles. `style.css` is written with Glassive's variable names, which the shell and embeds share; `clean.css` holds the Clean design tokens (light and dark) and `clean-bridge.css` gives the Glassive names Clean values.
- `apple/Tasks`: the iPhone and Mac apps, which show the web app in a web view (`Shell.swift`) so a deploy updates their screens, and keep sign-in, Siri, Spotlight, notifications and alarms native. See [The iPhone and Mac apps](apple-apps.md).
- `api/migrations`: immutable deployment migrations.

Known first-release limits are listed in the README. In particular, refresh polling is not real-time push; PostgreSQL labels are stored as JSON and label filtering is currently performed after the user-scoped query, which should be moved to an indexed query if accounts grow very large.
