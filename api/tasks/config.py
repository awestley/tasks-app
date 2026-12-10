from urllib.parse import urlsplit

from pydantic import field_validator
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=".env", extra="ignore")
    environment: str = "development"
    database_url: str = "sqlite:///./tasks.db"
    public_url: str = "http://localhost:5173"
    secret_key: str = "local-development-only-key-do-not-deploy"
    dev_login: bool = False
    apple_team_id: str = ""
    apple_key_id: str = ""
    apple_private_key: str = ""
    apple_web_client_id: str = ""
    apple_native_client_ids: str = ""
    apple_base_url: str = "https://appleid.apple.com"
    static_directory: str = "../web/dist"
    # Comma-separated Apple subjects or verified email addresses that may sign in. Required in production,
    # unless the shell handles sign in.
    allowed_apple_accounts: str = ""
    # Header a trusted proxy sets to the client's address, such as x-forwarded-for or do-connecting-ip.
    client_ip_header: str = ""

    # Hosting on DigitalOcean App Platform keeps the SQLite database in a Space: Litestream copies every
    # change there and the next container restores it. See docs/deployment.md.
    spaces_bucket: str = ""
    spaces_region: str = "nyc3"
    spaces_access_key_id: str = ""
    spaces_secret_access_key: str = ""
    spaces_prefix: str = "tasks"
    # Only for testing against another S3-compatible service; Spaces is reached at its regional address.
    spaces_endpoint_url: str = ""
    # Written by `python -m tasks.replica boot`: which copy of the database this process owns.
    replica_state_file: str = "/data/replica.json"

    # Personal Command: when SHELL_URL is set, the app runs inside the shell at that origin. People sign
    # in through the shell, and this API verifies the shell's tokens instead of running its own sign in.
    shell_url: str = ""
    shell_jwks_url: str = ""
    base_path: str = ""

    vapid_public_key: str = ""
    vapid_private_key: str = ""
    vapid_subject: str = ""
    apns_team_id: str = ""
    apns_key_id: str = ""
    apns_private_key: str = ""
    push_simulation_url: str = ""
    # Where Notebook's web app runs, so links to notes open there and pasted note addresses are recognized.
    notebook_web_url: str = ""

    # The in-app agent that fleshes out a task. Hidden unless an Anthropic API key is set.
    anthropic_api_key: str = ""
    agent_model: str = "claude-opus-5-5"
    agent_max_iterations: int = 25
    agent_timeout_seconds: int = 600
    # How long an MCP server may take to open a session before the agent goes on without it.
    agent_connect_timeout_seconds: float = 10
    # This server's own address as the agent reaches its MCP endpoint, usually the loopback the API listens on.
    agent_tasks_url: str = "http://127.0.0.1:8000"
    # JSON list of other MCP servers the agent may use: [{"name": "notebook", "url": "https://…/mcp", "token_env": "NOTEBOOK_TOKEN"}].
    # Each token is read from the named environment variable, so the list itself holds no secrets.
    agent_mcp_servers: str = "[]"

    # Voice capture. Parsing a transcript into draft tasks uses the Anthropic key above.
    voice_model: str = "claude-opus-5-5"
    voice_effort: str = "low"
    # Server-side transcription for the web app. ElevenLabs is used when both keys are set. The Apple apps
    # transcribe on device and do not need either.
    elevenlabs_api_key: str = ""
    elevenlabs_model: str = "scribe_v3"
    openai_api_key: str = ""
    openai_transcription_model: str = "gpt-transcribe"
    # Tools the agent never gets, in addition to every tool marked destructive. The agent works on one task, so
    # tools that close, create or rename other things are left out too.
    agent_blocked_tools: str = (
        "delete_task,delete_tasks,update_tasks,complete_task,reopen_task,snooze_task,create_task,create_tasks,add_task,"
        "create_project,propose_plan,"
        "update_project,add_heading,update_heading,uncheck_list,"
        "delete_project,apply_plan,set_next_step,"
        "delete_note,move_note,rename_note,create_notebook,rebuild_index,fix_link,link_notes,unlink_notes,"
        "review_auto_link"
    )

    @field_validator("public_url", "notebook_web_url", "shell_url")
    @classmethod
    def origin_without_trailing_slash(cls, value):
        # Browsers send Origin without one, so a trailing slash would fail every cookie write.
        return value.rstrip("/")

    @property
    def native_client_ids(self):
        return [value.strip() for value in self.apple_native_client_ids.split(",") if value.strip()]

    @property
    def production(self):
        return self.environment == "production"

    @property
    def shell_mode(self):
        return bool(self.shell_url)

    @property
    def jwks_url(self):
        return self.shell_jwks_url or self.shell_url.rstrip("/") + "/auth/.well-known/jwks.json"

    @property
    def apple_key_ready(self):
        values = (self.apple_team_id, self.apple_key_id, self.apple_private_key)
        # The app spec's REPLACE_ placeholders count as missing.
        return all(values) and not any("REPLACE" in value for value in values)

    @property
    def apple_ready(self):
        """Sign in with Apple on the web, which also needs a Services ID."""
        return self.apple_key_ready and bool(self.apple_web_client_id)

    @property
    def apple_native_ready(self):
        """Sign in with Apple in the iPhone and Mac apps, which needs only the key and the apps' bundle IDs."""
        return self.apple_key_ready and bool(self.native_client_ids)

    @property
    def replicated(self):
        return bool(self.spaces_bucket)

    @property
    def spaces_endpoint(self):
        return self.spaces_endpoint_url or f"https://{self.spaces_region}.digitaloceanspaces.com"

    @property
    def apple_account_allowlist(self):
        return {value.strip().lower() for value in self.allowed_apple_accounts.split(",") if value.strip()}

    def validate_production(self):
        if self.production:
            if self.push_simulation_url:
                raise RuntimeError("Push simulation is forbidden in production")
            if (
                self.dev_login
                or len(self.secret_key) < 32
                or self.secret_key.startswith("local-")
                or "REPLACE" in self.secret_key
            ):
                raise RuntimeError("Production requires a strong SECRET_KEY and DEV_LOGIN=false")
            if not self.public_url.startswith("https://"):
                raise RuntimeError("Production requires an HTTPS PUBLIC_URL")
            # SQLite is only safe in production when Litestream keeps a copy in a Space.
            if not self.database_url.startswith("postgres") and not (
                self.database_url.startswith("sqlite") and self.replicated
            ):
                raise RuntimeError("Production requires a PostgreSQL DATABASE_URL, or SQLite with SPACES_BUCKET")
            if self.replicated and not (self.spaces_access_key_id and self.spaces_secret_access_key):
                raise RuntimeError("SPACES_BUCKET requires SPACES_ACCESS_KEY_ID and SPACES_SECRET_ACCESS_KEY")
            if urlsplit(self.public_url).path:
                raise RuntimeError("PUBLIC_URL must be an origin, without a path")
            if self.notebook_web_url and not self.notebook_web_url.startswith("https://"):
                raise RuntimeError("NOTEBOOK_WEB_URL must use HTTPS in production")
            if self.shell_mode:
                if not self.shell_url.startswith("https://") or self.public_url != self.shell_url:
                    raise RuntimeError("Production in the shell requires an HTTPS SHELL_URL equal to PUBLIC_URL")
                if not self.base_path.startswith("/apps/"):
                    raise RuntimeError("Production in the shell requires BASE_PATH, such as /apps/tasks")
            else:
                # The shell decides who can sign in. On its own, this server has to.
                if self.apple_base_url != "https://appleid.apple.com" or not (
                    self.apple_ready or self.apple_native_ready
                ):
                    raise RuntimeError("Production requires configured Sign in with Apple")
                if not self.apple_account_allowlist or "REPLACE" in self.allowed_apple_accounts:
                    raise RuntimeError("Production requires ALLOWED_APPLE_ACCOUNTS so only your accounts can sign in")


settings = Settings()
settings.base_path = settings.base_path.rstrip("/")
settings.validate_production()
