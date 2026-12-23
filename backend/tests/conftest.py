import dataclasses
import os
import tempfile

from cryptography.fernet import Fernet

_dir = tempfile.mkdtemp(prefix="orvian-test-")
os.environ.update({
    "ORVIAN_JWT_SECRET": "x" * 40, "ORVIAN_ENCRYPTION_KEY": Fernet.generate_key().decode(),
    "ORVIAN_DATABASE_URL": os.environ.get("TEST_DATABASE_URL") or f"sqlite+aiosqlite:///{_dir}/test.db".replace("\\", "/"), "ORVIAN_ENV": "development",
    "ORVIAN_ANTHROPIC_API_KEY": "", "ORVIAN_OPENAI_API_KEY": "", "ORVIAN_GEMINI_API_KEY": "",
    "ORVIAN_TAVILY_API_KEY": "tvly-test", "ORVIAN_YOUTUBE_API_KEY": "", "ORVIAN_FISH_API_KEY": "", "ORVIAN_FISH_VOICE_ID": "", "ORVIAN_SIGNUP_EMAILS": "", "ORVIAN_HERMES_URL": "",
    "ORVIAN_GOOGLE_CLIENT_ID": "cid", "ORVIAN_GOOGLE_CLIENT_SECRET": "sec",
})

if os.environ.get("TEST_DATABASE_URL"):  # cada prueba tiene su bucle: con Postgres no pueden compartir conexiones
    from sqlalchemy.pool import NullPool

    from app import dburl

    _connection = dburl.connection
    dburl.connection = lambda url: (lambda u, o: (u, {**o, "poolclass": NullPool} if o else o))(
        *(lambda u, o: (u, {k: v for k, v in o.items() if not k.startswith("pool_")}))(*_connection(url)))

import uuid  # noqa: E402

import pytest  # noqa: E402

from app import security  # noqa: E402
from app.db import Conversation, Session, User, create_schema  # noqa: E402
from app.hub import Connection  # noqa: E402
from app.providers import registry  # noqa: E402
from app.providers.base import Finished, Msg, ProviderError, TextDelta, ToolCall  # noqa: E402


class Script:
    """Modelo guionizado, solo para pruebas. Cada paso: texto, lista de llamadas o excepción."""

    def __init__(self):
        self.steps, self.requests, self.background = [], [], '{"operations": []}'

    def provider(self, name):
        script = self

        class P:
            id = name

            async def stream(self, req):
                if not req.tools:  # extracción de memoria y resúmenes
                    script.requests.append(("bg", req))
                    yield Finished(Msg("assistant", script.background), 10, 0, 5)
                    return
                script.requests.append((name, dataclasses.replace(req, messages=list(req.messages))))
                step = script.steps.pop(0)
                if isinstance(step, Exception):
                    raise step
                if isinstance(step, str):
                    for w in step.split(" "):
                        yield TextDelta(w + " ")
                    yield Finished(Msg("assistant", step), 100, 0, 20)
                elif callable(step):
                    yield TextDelta("Empiezo ")
                    await step()
                else:
                    calls = [ToolCall(f"c{i}", n, a) for i, (n, a) in enumerate(step)]
                    yield Finished(Msg("assistant", "", calls), 100, 0, 20)

            async def list_models(self):
                return ["m"]

            async def embed(self, texts):
                return None

            async def close(self):
                pass

        return lambda key: P()


@pytest.fixture
async def script(monkeypatch):
    s = Script()
    for n in ("anthropic", "gemini", "openai"):
        monkeypatch.setitem(registry.PROVIDERS, n, s.provider(n))
    return s


@pytest.fixture(autouse=True)
async def schema():
    await create_schema()
    security.login_limiter._hits.clear()


async def make_user(**prefs) -> User:
    async with Session() as db:
        u = User(email=f"{uuid.uuid4().hex}@t.co", password_hash="x", prefs=prefs)
        db.add(u)
        await db.commit()
    return u


async def make_conv(user) -> str:
    async with Session() as db:
        c = Conversation(user_id=user.id)
        db.add(c)
        await db.commit()
        return c.id


class Phone(Connection):
    """Dispositivo de pruebas: contesta a cada petición con lo indicado en `answers`."""

    def __init__(self, user, caps=(), answers=None, tz="America/Bogota"):
        self.events, self.answers = [], answers or {}

        async def send(ev):
            self.events.append(ev)
            key = ev.get("action") or ev["type"]
            if key in self.answers:
                self.resolve(ev["id"], self.answers[key])

        super().__init__(user.id, send, {"platform": "android", "timezone": tz, "capabilities": list(caps)})


__all__ = ["Phone", "ProviderError", "make_conv", "make_user"]
