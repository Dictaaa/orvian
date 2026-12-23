import base64
import ssl

import pytest
from cryptography.fernet import Fernet
from sqlalchemy.engine import make_url

from app.config import Settings
from app.dburl import connection

NEON = "postgresql://ana:cl%40ve@ep-uno-dos-123-pooler.us-east-1.aws.neon.tech/neondb?sslmode=require&channel_binding=require"


def test_neon_address_is_accepted_as_given():
    url, options = connection(NEON)
    u = make_url(url)
    assert u.drivername == "postgresql+asyncpg" and u.host == "ep-uno-dos-123.us-east-1.aws.neon.tech"
    assert u.password == "cl@ve" and u.database == "neondb" and not u.query
    context = options["connect_args"]["ssl"]
    assert context.verify_mode == ssl.CERT_REQUIRED and context.check_hostname


def test_other_databases():
    assert connection("sqlite+aiosqlite:///./o.db") == ("sqlite+aiosqlite:///./o.db", {})
    url, options = connection("postgres://u@localhost:5433/x")
    assert url == "postgresql+asyncpg://u@localhost:5433/x" and "ssl" not in options["connect_args"]


def settings(**kw):
    return Settings(_env_file=None, jwt_secret="x" * 44, env="production", **kw)


def test_render_environment(monkeypatch):
    monkeypatch.setenv("RENDER", "true")
    monkeypatch.setenv("RENDER_EXTERNAL_URL", "https://mi-orvian.onrender.com")
    monkeypatch.delenv("ORVIAN_DATABASE_URL")
    key = base64.b64encode(b"\xfb\xff" * 16).decode()  # con + y /, como puede generarla Render
    assert "+" in key and "/" in key
    s = settings(database_url=NEON, encryption_key=key)
    assert s.public_url == "https://mi-orvian.onrender.com"
    f = Fernet(s.encryption_key.encode())
    assert f.decrypt(f.encrypt(b"ok")) == b"ok"
    with pytest.raises(ValueError, match="Neon"):
        settings(encryption_key=key)


def test_signup_only_for_listed_emails():
    s = settings(public_url="https://a.b", signup_emails=" Ana@x.co, luis@x.co")
    assert s.may_sign_up("ana@x.co") and not s.may_sign_up("otra@x.co")
    assert settings(public_url="https://a.b").may_sign_up("otra@x.co")
    assert not settings(public_url="https://a.b", allow_signup=False, signup_emails="ana@x.co").may_sign_up("ana@x.co")
