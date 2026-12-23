"""Contraseñas, tokens de sesión y cifrado de credenciales."""
import hashlib
import secrets
import time
from collections import defaultdict, deque
from datetime import timedelta

import jwt
from argon2 import PasswordHasher
from argon2.exceptions import Argon2Error, InvalidHashError
from cryptography.fernet import Fernet
from fastapi import Depends, HTTPException
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy import delete, select, update

from .config import get_settings
from .db import Credential, RefreshToken, Session, User, new_id, now

_hasher = PasswordHasher()
_DUMMY_HASH = _hasher.hash("no-existe")
_bearer = HTTPBearer(auto_error=False)


def hash_password(password: str) -> str:
    return _hasher.hash(password)


def verify_password(password: str, hashed: str | None) -> bool:
    """Con usuario inexistente se comprueba igualmente un hash, para no revelar qué correos existen."""
    try:
        return _hasher.verify(hashed or _DUMMY_HASH, password) and hashed is not None
    except (Argon2Error, InvalidHashError):
        return False


def sign(claims: dict, purpose: str, seconds: int) -> str:
    t = int(time.time())
    return jwt.encode({**claims, "aud": purpose, "iat": t, "exp": t + seconds}, get_settings().jwt_secret, "HS256")


def verify(token: str, purpose: str) -> dict | None:
    try:
        return jwt.decode(token, get_settings().jwt_secret, ["HS256"], audience=purpose)
    except jwt.PyJWTError:
        return None


def _digest(token: str) -> str:
    return hashlib.sha256(token.encode()).hexdigest()


async def issue_tokens(user_id: str, device: str = "", family: str | None = None) -> dict:
    s = get_settings()
    refresh = secrets.token_urlsafe(48)
    family = family or new_id()
    async with Session() as db:
        db.add(RefreshToken(user_id=user_id, family=family, token_hash=_digest(refresh), device=device[:120],
                            expires_at=now() + timedelta(days=s.refresh_days)))
        await db.commit()
    access = sign({"sub": user_id, "sid": family}, "access", s.access_minutes * 60)
    return {"access_token": access, "refresh_token": refresh, "expires_in": s.access_minutes * 60}


async def rotate_tokens(refresh: str) -> dict:
    """Cada token de refresco vale una vez. Si se reutiliza, alguien lo copió: se cierra esa sesión."""
    async with Session() as db:
        row = await db.scalar(select(RefreshToken).where(RefreshToken.token_hash == _digest(refresh)))
        if row is None or row.expires_at < now():
            raise HTTPException(401, "Sesión caducada")
        claimed = await db.execute(update(RefreshToken).where(RefreshToken.id == row.id, RefreshToken.used.is_(False))
                                   .values(used=True))
        if claimed.rowcount != 1:
            await db.execute(delete(RefreshToken).where(RefreshToken.family == row.family))
            await db.commit()
            raise HTTPException(401, "Sesión revocada")
        await db.commit()
    return await issue_tokens(row.user_id, row.device, row.family)


async def user_from_access(token: str) -> tuple[User, str] | None:
    claims = verify(token, "access")
    if not claims:
        return None
    async with Session() as db:
        # La sesión debe seguir viva: cerrar sesión invalida también el token de acceso
        alive = await db.scalar(select(RefreshToken.id).where(RefreshToken.family == claims["sid"]).limit(1))
        user = await db.get(User, claims["sub"]) if alive else None
    return (user, claims["sid"]) if user else None


async def current_user(cred: HTTPAuthorizationCredentials | None = Depends(_bearer)) -> User:
    found = await user_from_access(cred.credentials) if cred else None
    if not found:
        raise HTTPException(401, "No autenticado")
    return found[0]


async def current_session(cred: HTTPAuthorizationCredentials | None = Depends(_bearer)) -> str:
    found = await user_from_access(cred.credentials) if cred else None
    if not found:
        raise HTTPException(401, "No autenticado")
    return found[1]


# --- Credenciales cifradas -------------------------------------------------

def _fernet() -> Fernet:
    return Fernet(get_settings().encryption_key.encode())


async def store_credential(user_id: str, kind: str, secret: str, hint: str = "") -> None:
    async with Session() as db:
        await db.merge(Credential(user_id=user_id, kind=kind, secret=_fernet().encrypt(secret.encode()), hint=hint,
                                  updated_at=now()))
        await db.commit()


async def load_credential(user_id: str, kind: str) -> str | None:
    async with Session() as db:
        row = await db.get(Credential, (user_id, kind))
    return _fernet().decrypt(row.secret).decode() if row else None


async def delete_credential(user_id: str, kind: str) -> None:
    async with Session() as db:
        await db.execute(delete(Credential).where(Credential.user_id == user_id, Credential.kind == kind))
        await db.commit()


class RateLimiter:
    """Ventana deslizante en memoria. Con varios procesos hay que moverla a Redis."""

    def __init__(self, limit: int, seconds: float):
        self.limit, self.seconds = limit, seconds
        self._hits: dict[str, deque] = defaultdict(deque)

    def allow(self, key: str) -> bool:
        t = time.monotonic()
        if len(self._hits) > 10_000:
            self._hits = defaultdict(deque, {k: v for k, v in self._hits.items() if v and v[-1] > t - self.seconds})
        hits = self._hits[key]
        while hits and hits[0] <= t - self.seconds:
            hits.popleft()
        if len(hits) >= self.limit:
            return False
        hits.append(t)
        return True


login_limiter = RateLimiter(8, 300)
message_limiter = RateLimiter(30, 60)
speech_limiter = RateLimiter(90, 60)
