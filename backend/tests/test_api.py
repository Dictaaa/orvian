import uuid

import pytest
from fastapi.testclient import TestClient

from app.main import app
from app.tools import google


@pytest.fixture
def client():
    with TestClient(app) as c:
        yield c


def signup(c):
    mail = f"{uuid.uuid4().hex}@example.com"
    r = c.post("/v1/auth/register", json={"email": mail, "password": "una-clave-larga"})
    assert r.status_code == 201, r.text
    t = r.json()
    return mail, t, {"Authorization": f"Bearer {t['access_token']}"}


def test_everything_requires_login(client):
    public = {"/v1/auth/register", "/v1/auth/login", "/v1/auth/refresh", "/v1/google/callback", "/health"}
    checked = 0
    for path, ops in client.get("/openapi.json").json()["paths"].items():
        for method in ops:
            if path in public:
                continue
            url = path.replace("{name}", "openai").replace("{cid}", "x").replace("{mid}", "x").replace("{tid}", "x")
            assert client.request(method, url).status_code == 401, (method, path)
            checked += 1
    assert checked > 20


def test_natural_voice(client, monkeypatch):
    import httpx

    from app import speech
    _, _, h = signup(client)
    cfg = speech.get_settings()
    monkeypatch.setattr(cfg, "fish_api_key", "")
    assert client.post("/v1/speech", headers=h, json={"text": "Hola"}).status_code == 404
    sent, reply = [], [httpx.Response(200, content=b"\x01\x02")]

    async def post(self, url, **kw):
        sent.append(kw)
        return reply[0]

    monkeypatch.setattr(cfg, "fish_api_key", "fish-secreta")
    monkeypatch.setattr(speech.httpx.AsyncClient, "post", post)
    assert client.patch("/v1/me/prefs", headers=h, json={"speech_voice": "nadie"}).status_code == 422
    assert client.patch("/v1/me/prefs", headers=h, json={"speech_voice": "javier", "voice_mode": "natural"}).status_code == 200
    r = client.post("/v1/speech", headers=h, json={"text": "Sí, señor."})
    assert r.content == b"\x01\x02"
    assert sent[0]["headers"]["model"] == "s3-pro-free" and sent[0]["json"]["reference_id"] == speech.VOICES["javier"][1]
    assert "fish-secreta" not in client.get("/v1/me", headers=h).text
    _, _, other = signup(client)
    assert client.get("/v1/me", headers=other).json()["prefs"]["speech_voice"] == "julio"
    monkeypatch.setattr(cfg, "fish_voice_id", "a" * 32)
    client.patch("/v1/me/prefs", headers=other, json={"effort": "low"})
    assert client.get("/v1/me", headers=other).json()["prefs"]["speech_voice"] == "propia"
    client.post("/v1/speech", headers=other, json={"text": "Hola"})
    assert sent[-1]["json"]["reference_id"] == "a" * 32
    reply[0] = httpx.Response(429, text="limit")
    assert client.post("/v1/speech", headers=h, json={"text": "Hola"}).status_code == 502
    reply[0] = httpx.Response(402, headers={"x-fish-error-code": "api_key_spend_limit_exceeded"})
    assert "tope de gasto" in client.post("/v1/speech", headers=h, json={"text": "Hola"}).json()["detail"]


def test_refresh_reuse_revokes_session(client):
    _, t, h = signup(client)
    assert client.post("/v1/auth/refresh", json={"refresh_token": t["refresh_token"]}).status_code == 200
    assert client.post("/v1/auth/refresh", json={"refresh_token": t["refresh_token"]}).status_code == 401
    assert client.get("/v1/me", headers=h).status_code == 401


def test_logout_and_login(client):
    mail, _, h = signup(client)
    assert client.post("/v1/auth/logout", headers=h).status_code == 204
    assert client.get("/v1/me", headers=h).status_code == 401
    assert client.post("/v1/auth/login", json={"email": mail, "password": "otra-clave-larga"}).status_code == 401
    assert client.post("/v1/auth/login", json={"email": mail, "password": "una-clave-larga"}).status_code == 200


def test_login_is_throttled(client):
    codes = [client.post("/v1/auth/login", json={"email": "a@example.com", "password": "mala-clave-1"}).status_code
             for _ in range(10)]
    assert codes[0] == 401 and codes[-1] == 429


def test_users_cannot_touch_each_others_data(client):
    _, _, a = signup(client)
    _, _, b = signup(client)
    m = client.post("/v1/memories", headers=a, json={"kind": "goal", "text": "Correr un maratón"}).json()
    assert client.get("/v1/memories", headers=b).json() == []
    assert client.delete(f"/v1/memories/{m['id']}", headers=b).status_code == 404
    assert client.put(f"/v1/memories/{m['id']}", headers=b, json={"kind": "goal", "text": "x y"}).status_code == 404
    assert len(client.get("/v1/memories", headers=a).json()) == 1


def test_key_is_never_returned(client, script):
    _, _, h = signup(client)
    key = "sk-secreto-1234567890"
    assert client.put("/v1/providers/openai/key", headers=h, json={"key": key}).status_code == 200
    body = client.get("/v1/providers", headers=h).text
    assert key not in body and "…7890" in body
    assert key not in client.get("/v1/me/export", headers=h).text
    assert client.get("/v1/me", headers=h).json()["active_brains"][0]["provider"] == "openai"


def test_prefs_validation(client):
    _, _, h = signup(client)
    ok = client.patch("/v1/me/prefs", headers=h, json={"primary": {"provider": "gemini", "model": "gemini-3.8-flash"}})
    assert ok.status_code == 200
    for bad in ({"live_voice": "nadie"}, {"admin": True}, {"primary": {"provider": "inventado", "model": "x"}}):
        assert client.patch("/v1/me/prefs", headers=h, json=bad).status_code == 422
    assert client.get("/v1/me", headers=h).json()["prefs"]["primary"]["provider"] == "gemini"


def test_delete_account(client):
    mail, _, h = signup(client)
    client.post("/v1/memories", headers=h, json={"kind": "goal", "text": "Algo"})
    assert client.post("/v1/me/delete", headers=h, json={"password": "incorrecta"}).status_code == 403
    assert client.post("/v1/me/delete", headers=h, json={"password": "una-clave-larga"}).status_code == 204
    assert client.post("/v1/auth/login", json={"email": mail, "password": "una-clave-larga"}).status_code == 401


def test_websocket_turn_with_device_action(client, script):
    _, t, h = signup(client)
    client.put("/v1/providers/anthropic/key", headers=h, json={"key": "k" * 20})
    script.steps = [[("open_app", {"name": "Cámara"})], "Abierta."]
    with client.websocket_connect("/v1/ws") as ws:
        ws.send_json({"type": "auth", "token": t["access_token"],
                      "hello": {"platform": "android", "timezone": "Europe/Madrid", "capabilities": ["open_app"]}})
        assert ws.receive_json()["type"] == "ready"
        ws.send_json({"type": "user_message", "text": "abre la cámara"})
        while (ev := ws.receive_json())["type"] != "device_action":
            pass
        assert ev["params"] == {"name": "Cámara"}
        ws.send_json({"type": "result", "id": ev["id"], "result": {"status": "done"}})
        while (ev := ws.receive_json())["type"] != "done":
            pass
    assert ev["actions"][0]["status"] == "done"
    [c] = client.get("/v1/conversations", headers=h).json()
    assert c["title"] == "abre la cámara"


def test_websocket_rejects_bad_token(client):
    with client.websocket_connect("/v1/ws") as ws:
        ws.send_json({"type": "auth", "token": "falso"})
        assert ws.receive_json() == {"type": "unauthorized"}
        assert ws.receive()["code"] == 4401


def test_google_ticket_only_works_for_its_owner(client):
    from urllib.parse import parse_qs, urlparse
    _, _, a = signup(client)
    _, _, b = signup(client)
    url = client.get("/v1/google/connect", headers=a).json()["url"]
    state = parse_qs(urlparse(url).query)["state"][0]
    sealed = google.ticket(state, "codigo")
    r = client.post("/v1/google/complete", headers=b, json={"ticket": sealed})
    assert r.status_code == 400 and "no es válido" in r.json()["detail"]
    assert client.get("/v1/google/callback?state=x&code=y").status_code == 400
