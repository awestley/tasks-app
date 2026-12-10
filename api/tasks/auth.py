import base64
import hashlib
import ipaddress
import logging
import secrets
import time
from datetime import timedelta
from functools import cache
from types import SimpleNamespace
from urllib.parse import urlencode

import httpx
import jwt
from cryptography.fernet import Fernet
from fastapi import APIRouter, Depends, HTTPException, Query, Request, Response, Security
from fastapi.responses import RedirectResponse
from fastapi.security import APIKeyCookie, HTTPBearer
from pydantic import Field
from sqlalchemy import delete, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session
from starlette.concurrency import run_in_threadpool

from .config import settings
from .db import Challenge, Credential, User, get_db, now
from .schemas import Model

router = APIRouter(prefix="/auth", tags=["Authentication"])
SESSION_COOKIE = "tasks_session"
# The __Host- prefix makes a browser refuse the cookie unless it is Secure, host-only and path-wide, so a sibling
# subdomain cannot plant or overwrite it. The binding cookie is always Secure; the session cookie is only Secure
# in production, because development runs over plain HTTP.
BINDING_COOKIE = "__Host-apple_binding"
# The Mac app signs in through the web flow, because Apple allows Sign in with Apple in a Mac app only when it
# comes from the Mac App Store. The app sends the SHA-256 of a secret it keeps; the server remembers it in this
# cookie and, after Apple, hands the app a one-time code that only that secret can redeem.
APP_COOKIE = "__Host-apple_app"
APP_CALLBACK = "com.westley.tasks://signed-in"
LOCAL_USER = "local-demo"
SHELL_COOKIE = "pc_session"
SHELL_AUDIENCE = "personal-command"
log = logging.getLogger(__name__)


def session_cookie():
    return "__Host-" + SESSION_COOKIE if settings.production else SESSION_COOKIE


def client_address(request):
    """Behind a proxy every connection comes from the proxy, so use the address it reports."""
    if settings.client_ip_header:
        # A proxy appends what it saw, so only the last entry cannot be supplied by the client.
        reported = request.headers.get(settings.client_ip_header, "").split(",")[-1].strip()
        if reported:
            return reported
    return request.client.host if request.client else "unknown"


def from_this_computer(request):
    try:
        address = ipaddress.ip_address(client_address(request))
    except ValueError:
        return False
    mapped = getattr(address, "ipv4_mapped", None)
    return address.is_loopback or bool(mapped and mapped.is_loopback)


def digest(value):
    return hashlib.sha256(value.encode()).hexdigest()


def trusted_origin(request):
    """Accept the public URL, and in development also the API's own origin (the built app served on its port)."""
    origin = request.headers.get("origin")
    if origin == settings.public_url:
        return True
    if settings.production or origin != f"{request.url.scheme}://{request.url.netloc}":
        return False
    # The API's own origin comes from the Host header, so DNS rebinding could otherwise pose as it.
    return request.url.hostname in {"localhost", "127.0.0.1", "::1"}


@cache
def shell_keys():
    # Keys are cached and refetched when a token names a key id not seen yet (key rotation).
    return jwt.PyJWKClient(settings.jwks_url, cache_keys=True, lifespan=600, timeout=5)


SHELL_LEEWAY = 30


def verify_shell_token(token):
    """Claims of a valid access token from the shell's identity service, or None."""
    try:
        key = shell_keys().get_signing_key_from_jwt(token).key
        claims = jwt.decode(
            token,
            key,
            algorithms=["ES256"],
            audience=SHELL_AUDIENCE,
            issuer=settings.shell_url,
            leeway=SHELL_LEEWAY,
            options={"require": ["exp", "iat", "sub", "iss", "aud"]},
        )
    except jwt.PyJWKClientConnectionError as error:
        # The shell's keys can't be fetched, which says nothing about this token, so it isn't "signed out".
        raise HTTPException(503, "Can't check your session right now. Try again shortly.") from error
    except (jwt.PyJWTError, ValueError, TypeError):
        return None
    return claims if isinstance(claims.get("sub"), str) and 0 < len(claims["sub"]) <= 200 else None


def shell_user(db, claims):
    """The user for a shell identity, created on first use. Data stays keyed by this row, so it survives a
    change of sign in provider in the shell (the sub is stable)."""
    user = db.scalar(select(User).where(User.shell_sub == claims["sub"]))
    if user:
        return user
    user = User(
        apple_sub="shell:" + claims["sub"],
        shell_sub=claims["sub"],
        email=str(claims.get("email") or "")[:320],
        name="My workspace",
    )
    db.add(user)
    try:
        db.commit()
    except IntegrityError:
        # A new user's panes load together, so several requests can be the first. One of them won.
        db.rollback()
        user = db.scalar(select(User).where(User.shell_sub == claims["sub"]))
        if not user:
            raise
    return user


def looks_like_jwt(token):
    return token.count(".") == 2 and not token.startswith("tw_")


def cipher():
    return Fernet(base64.urlsafe_b64encode(hashlib.sha256(settings.secret_key.encode()).digest()))


def authenticate(
    request: Request,
    db: Session = Depends(get_db),
    bearer_scheme=Security(HTTPBearer(auto_error=False)),
    cookie_scheme=Security(
        APIKeyCookie(
            name=SESSION_COOKIE,
            auto_error=False,
            description="Browser session. Named __Host-tasks_session in production.",
        )
    ),
):
    authorization = request.headers.get("authorization", "")
    bearer = authorization.startswith("Bearer ")
    shell_cookie = settings.shell_mode and not bearer and request.cookies.get(SHELL_COOKIE)
    token = authorization[7:] if bearer else (shell_cookie or request.cookies.get(session_cookie()))
    if not token:
        raise HTTPException(401, "Sign in required")
    if not bearer and request.method not in {"GET", "HEAD", "OPTIONS"}:
        if not trusted_origin(request):
            raise HTTPException(403, "Invalid request origin")
    if settings.shell_mode and looks_like_jwt(token):
        claims = verify_shell_token(token)
        if not claims:
            raise HTTPException(401, "Session expired")
        request.state.credential = SimpleNamespace(kind="shell", id=None, expires=claims["exp"])
        return shell_user(db, claims)
    credential = db.scalar(select(Credential).where(Credential.digest == digest(token), Credential.expires_at > now()))
    if not credential:
        raise HTTPException(401, "Session expired or token revoked")
    request.state.credential = credential
    return db.get(User, credential.user_id)


# Credentials that act for the user without being a signed-in device. They cannot manage credentials or the account.
DELEGATED_KINDS = ("api", "agent")
LIFETIMES = {"api": timedelta(days=90), "agent": timedelta(minutes=15)}


def still_signed_in(db, credential):
    """Whether what opened a long-lived connection still counts: a shell token until it expires, and a stored
    credential until it expires or is revoked."""
    if credential.kind == "shell":
        return time.time() < credential.expires + SHELL_LEEWAY
    query = select(Credential.id).where(Credential.id == credential.id, Credential.expires_at > now())
    return db.scalar(query) is not None


def session_only(request):
    if request.state.credential.kind in DELEGATED_KINDS:
        raise HTTPException(403, "Sign in to manage credentials or your account")


def issue(db, user, kind="web", name="Session"):
    token = "tw_" + secrets.token_urlsafe(40)
    credential = Credential(
        user_id=user.id,
        digest=digest(token),
        name=name,
        kind=kind,
        expires_at=now() + LIFETIMES.get(kind, timedelta(days=30)),
    )
    db.add(credential)
    db.commit()
    return token, credential


def set_session_cookie(response, token):
    response.set_cookie(
        session_cookie(), token, httponly=True, secure=settings.production, samesite="lax", max_age=30 * 86400
    )


def clear_session_cookie(response):
    # Browsers only replace a cookie, including to delete it, when the attributes match how it was set.
    response.delete_cookie(session_cookie(), httponly=True, secure=settings.production, samesite="lax")


def apple_secret(client_id):
    return jwt.encode(
        {
            "iss": settings.apple_team_id,
            "iat": now(),
            "exp": now() + timedelta(minutes=5),
            "aud": "https://appleid.apple.com",
            "sub": client_id,
        },
        settings.apple_private_key.replace("\\n", "\n"),
        algorithm="ES256",
        headers={"kid": settings.apple_key_id},
    )


def exchange(code, challenge):
    try:
        with httpx.Client(timeout=10) as client:
            data = {
                "client_id": challenge.client_id,
                "client_secret": apple_secret(challenge.client_id),
                "code": code,
                "grant_type": "authorization_code",
            }
            if challenge.kind == "web":
                data["redirect_uri"] = settings.public_url + "/auth/apple/callback"
            response = client.post(settings.apple_base_url + "/auth/token", data=data)
            response.raise_for_status()
            tokens = response.json()
            keys_response = client.get(settings.apple_base_url + "/auth/keys")
            keys_response.raise_for_status()
            keys = jwt.PyJWKSet.from_dict(keys_response.json())
            header = jwt.get_unverified_header(tokens["id_token"])
            key = next(k.key for k in keys.keys if k.key_id == header.get("kid"))
            claims = jwt.decode(
                tokens["id_token"],
                key,
                algorithms=["RS256"],
                audience=challenge.client_id,
                issuer="https://appleid.apple.com",
                options={"require": ["exp", "iat", "sub", "nonce"]},
            )
            if not secrets.compare_digest(claims["nonce"], challenge.nonce):
                raise ValueError("Invalid nonce")
            return claims, tokens
    except (httpx.HTTPError, jwt.PyJWTError, KeyError, ValueError, StopIteration, TypeError) as error:
        raise HTTPException(401, "Apple sign-in could not be verified. Please start again.") from error


def new_challenge(db, kind, client_id, binding=""):
    db.execute(delete(Challenge).where(Challenge.expires_at < now()))
    challenge = Challenge(
        id=secrets.token_urlsafe(32),
        nonce=secrets.token_urlsafe(32),
        binding=binding,
        kind=kind,
        client_id=client_id,
        expires_at=now() + timedelta(minutes=10),
    )
    db.add(challenge)
    db.commit()
    return challenge


def consume(db, challenge_id, kind, binding=""):
    challenge = db.get(Challenge, challenge_id)
    if (
        not challenge
        or challenge.kind != kind
        or challenge.expires_at < now()
        or not secrets.compare_digest(challenge.binding, binding)
    ):
        raise HTTPException(400, "Sign-in expired. Please start again.")
    # Atomic consumption prevents replay, including concurrent requests.
    result = db.execute(delete(Challenge).where(Challenge.id == challenge_id))
    db.commit()
    if result.rowcount != 1:
        raise HTTPException(400, "Sign-in already used")
    return challenge


def account_allowed(claims):
    allowlist = settings.apple_account_allowlist
    if not allowlist:
        return not settings.production
    if claims["sub"].lower() in allowlist:
        return True
    # Apple sends email_verified as either a boolean or the string "true".
    email = str(claims.get("email", "")).lower()
    return email in allowlist and str(claims.get("email_verified", "")).lower() == "true"


def apple_user(db, claims, tokens, client_id):
    if not account_allowed(claims):
        # The subject is opaque, and logging it lets the owner add their own account after a first attempt.
        log.warning("Refused Apple sign-in for subject %s", claims["sub"])
        raise HTTPException(403, "This Apple account is not allowed on this server.")
    user = db.scalar(select(User).where(User.apple_sub == claims["sub"]))
    if not user:
        user = User(apple_sub=claims["sub"], email=claims.get("email", ""), name="My workspace")
        db.add(user)
        db.flush()
    if tokens.get("refresh_token"):
        user.apple_refresh = cipher().encrypt(tokens["refresh_token"].encode()).decode()
        user.apple_client_id = client_id
    db.commit()
    return user


@router.get("/config")
def config():
    if settings.shell_mode:
        # Sign in happens in the shell; the web app sends people there.
        return {"apple_enabled": False, "dev_login": False, "shell": True}
    # The web app reads apple_enabled; the iPhone and Mac apps read apple_native_enabled when the server sends it.
    return {
        "apple_enabled": settings.apple_ready,
        "apple_native_enabled": settings.apple_native_ready,
        "dev_login": settings.dev_login and not settings.production,
    }


def own_sign_in():
    if settings.shell_mode:
        raise HTTPException(404, "Sign in through the shell")


def require_local_sign_in(request):
    """Development sign-in skips identity checks, so it exists only outside production and answers only this computer."""
    own_sign_in()
    if settings.production or not settings.dev_login:
        raise HTTPException(404)
    if not from_this_computer(request):
        raise HTTPException(403, "Local sign-in only accepts requests from this computer")


def local_user(db):
    user = db.scalar(select(User).where(User.apple_sub == LOCAL_USER))
    if not user:
        user = User(apple_sub=LOCAL_USER, name="Local workspace", email="")
        db.add(user)
        db.commit()
    return user


@router.post("/dev")
def dev(response: Response, request: Request, db: Session = Depends(get_db)):
    """Signs the browser in to the local development workspace."""
    require_local_sign_in(request)
    if not trusted_origin(request):
        raise HTTPException(403, "Invalid request origin")
    token, _ = issue(db, local_user(db))
    set_session_cookie(response, token)
    return {"ok": True}


@router.post("/dev/native")
def dev_native(request: Request, db: Session = Depends(get_db)):
    """Signs a development build of the Mac or iPhone app in to the local development workspace."""
    require_local_sign_in(request)
    # Browsers send Origin with every POST, so its absence means an app rather than a web page forging the request.
    if "origin" in request.headers:
        raise HTTPException(403, "Invalid request origin")
    token, credential = issue(db, local_user(db), "native")
    return {"access_token": token, "token_type": "bearer", "expires_at": credential.expires_at}


def app_binding(binding, app):
    return digest(binding + ":" + app) if app else digest(binding)


@router.get("/apple/start")
def apple_start(
    app: str | None = Query(None, pattern="^[0-9a-f]{64}$", description="For the Mac app: SHA-256 of its secret"),
    db: Session = Depends(get_db),
):
    own_sign_in()
    if not settings.apple_ready:
        raise HTTPException(503, "Sign in with Apple is not configured")
    binding = secrets.token_urlsafe(32)
    challenge = new_challenge(db, "web-app" if app else "web", settings.apple_web_client_id, app_binding(binding, app))
    query = urlencode(
        {
            "client_id": challenge.client_id,
            "redirect_uri": settings.public_url + "/auth/apple/callback",
            "response_type": "code",
            "response_mode": "form_post",
            "scope": "name email",
            "state": challenge.id,
            "nonce": challenge.nonce,
        }
    )
    response = RedirectResponse(settings.apple_base_url + "/auth/authorize?" + query)
    response.set_cookie(BINDING_COOKIE, binding, secure=True, httponly=True, samesite="none", max_age=600)
    if app:
        response.set_cookie(APP_COOKIE, app, secure=True, httponly=True, samesite="none", max_age=600)
    else:
        response.delete_cookie(APP_COOKIE, secure=True, httponly=True, samesite="none")
    return response


@router.post("/apple/callback")
async def apple_callback(request: Request, db: Session = Depends(get_db)):
    own_sign_in()
    form = await request.form()
    app = request.cookies.get(APP_COOKIE, "")
    binding = app_binding(request.cookies.get(BINDING_COOKIE, ""), app)
    try:
        challenge = consume(db, str(form.get("state", "")), "web-app" if app else "web", binding)
        claims, tokens = await run_in_threadpool(exchange, str(form.get("code", "")), challenge)
        user = apple_user(db, claims, tokens, challenge.client_id)
        if app:
            # A one-time code for the app, redeemable only with the secret whose hash started this sign-in.
            handoff = Challenge(
                id=secrets.token_urlsafe(32),
                nonce=secrets.token_urlsafe(16),
                binding=app,
                kind="handoff",
                client_id=user.id,
                expires_at=now() + timedelta(minutes=2),
            )
            db.add(handoff)
            db.commit()
            response = RedirectResponse(APP_CALLBACK + "?" + urlencode({"code": handoff.id}), status_code=303)
        else:
            token, _ = issue(db, user)
            response = RedirectResponse(settings.public_url, status_code=303)
            set_session_cookie(response, token)
    except HTTPException as error:
        reason = "denied" if error.status_code == 403 else "1"
        target = APP_CALLBACK + "?error=" if app else settings.public_url + "/?auth_error="
        response = RedirectResponse(target + reason, status_code=303)
    response.delete_cookie(BINDING_COOKIE, secure=True, httponly=True, samesite="none")
    response.delete_cookie(APP_COOKIE, secure=True, httponly=True, samesite="none")
    return response


class AppHandoff(Model):
    code: str = Field(max_length=100)
    verifier: str = Field(min_length=32, max_length=200)


@router.post("/apple/handoff")
def app_handoff(data: AppHandoff, db: Session = Depends(get_db)):
    """Finishes the Mac app's web sign-in: the one-time code from the redirect plus the app's secret."""
    own_sign_in()
    challenge = consume(db, data.code, "handoff", digest(data.verifier))
    user = db.get(User, challenge.client_id)
    if not user:
        raise HTTPException(400, "Sign-in expired. Please start again.")
    token, credential = issue(db, user, "native")
    return {"access_token": token, "token_type": "bearer", "expires_at": credential.expires_at}


class NativeChallenge(Model):
    client_id: str = Field(max_length=255)


class NativeExchange(Model):
    challenge_id: str = Field(max_length=100)
    code: str = Field(min_length=1, max_length=4096)


@router.post("/apple/challenge")
def native_challenge(data: NativeChallenge, db: Session = Depends(get_db)):
    own_sign_in()
    if not settings.apple_native_ready:
        raise HTTPException(503, "Sign in with Apple is not configured")
    if data.client_id not in settings.native_client_ids:
        raise HTTPException(400, "This app is not registered for Sign in with Apple on this server.")
    challenge = new_challenge(db, "native", data.client_id)
    return {"challenge_id": challenge.id, "nonce": challenge.nonce}


@router.post("/apple/native")
def native_exchange(data: NativeExchange, db: Session = Depends(get_db)):
    own_sign_in()
    challenge = consume(db, data.challenge_id, "native")
    claims, tokens = exchange(data.code, challenge)
    user = apple_user(db, claims, tokens, challenge.client_id)
    token, credential = issue(db, user, "native")
    return {"access_token": token, "token_type": "bearer", "expires_at": credential.expires_at}


class WebHandoff(Model):
    name: str = Field("App", min_length=1, max_length=60, description="Name of the web session, shown in Sessions")


WEB_HANDOFF_LIFETIME = timedelta(seconds=60)


@router.post("/web-handoff")
def start_web_handoff(
    request: Request, data: WebHandoff | None = None, user=Depends(authenticate), db: Session = Depends(get_db)
):
    """A one-time code that signs the app's own web view in. Only the iPhone or Mac app's session can ask for one;
    the web view then opens GET /auth/web-handoff?code=... within a minute."""
    own_sign_in()
    if request.state.credential.kind != "native":
        raise HTTPException(403, "Only the iPhone and Mac apps can hand their session to a web view")
    db.execute(delete(Challenge).where(Challenge.expires_at < now()))
    # The session's name rides in the nonce, which this kind of code does not otherwise use.
    handoff = Challenge(
        id=secrets.token_urlsafe(32),
        nonce=(data or WebHandoff()).name,
        binding="",
        kind="web-handoff",
        client_id=user.id,
        expires_at=now() + WEB_HANDOFF_LIFETIME,
    )
    db.add(handoff)
    db.commit()
    return {"code": handoff.id, "expires_at": handoff.expires_at}


@router.get("/web-handoff", response_class=RedirectResponse, status_code=303)
def finish_web_handoff(
    request: Request,
    code: str = Query("", description="The code from POST /auth/web-handoff"),
    db: Session = Depends(get_db),
):
    """Redeems a code from POST /auth/web-handoff once: sets a web session cookie and opens the app."""
    own_sign_in()
    # Relative to the address this request came in on, so a development server on another port keeps its origin.
    root = request.scope.get("root_path", "").rstrip("/") + "/"
    try:
        challenge = consume(db, code, "web-handoff")
        user = db.get(User, challenge.client_id)
        if not user:
            raise HTTPException(400, "Sign-in expired. Please start again.")
    except HTTPException:
        return RedirectResponse(root + "?auth_error=1", status_code=303)
    token, _ = issue(db, user, "web", challenge.nonce)
    response = RedirectResponse(root, status_code=303)
    set_session_cookie(response, token)
    return response


@router.post("/logout")
def logout(request: Request, response: Response, user=Depends(authenticate), db: Session = Depends(get_db)):
    if request.state.credential.kind == "shell":
        raise HTTPException(400, "Sign out from the shell")
    db.delete(request.state.credential)
    db.commit()
    clear_session_cookie(response)
    return {"ok": True}


def revoke_apple(user):
    if not user.apple_refresh:
        return
    try:
        with httpx.Client(timeout=10) as client:
            response = client.post(
                settings.apple_base_url + "/auth/revoke",
                data={
                    "client_id": user.apple_client_id,
                    "client_secret": apple_secret(user.apple_client_id),
                    "token": cipher().decrypt(user.apple_refresh.encode()).decode(),
                    "token_type_hint": "refresh_token",
                },
            )
            response.raise_for_status()
    except Exception as error:
        raise HTTPException(503, "Apple authorization could not be revoked. Please retry account deletion.") from error
