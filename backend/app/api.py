import asyncio
import logging
from datetime import timedelta
from typing import Literal

from fastapi import APIRouter, Depends, HTTPException, Request, WebSocket, WebSocketDisconnect
from fastapi.responses import HTMLResponse, Response
from pydantic import BaseModel, EmailStr, Field
from sqlalchemy import delete, func, select, update
from sqlalchemy.exc import IntegrityError

from . import agent, memory, security, speech, usage
from .config import get_settings
from .db import Conversation, Memory, Message, RefreshToken, Session, Task, Usage, User, now
from .hub import Connection, hub
from .providers import registry
from .providers.base import ProviderError
from .providers.catalog import CATALOG, recommend
from .security import current_session, current_user
from .tools import google
from .tools.base import ToolError
from .voice import VOICES, VoiceCall

log = logging.getLogger(__name__)
router = APIRouter(prefix="/v1")

# --- Cuenta y sesión --------------------------------------------------------


class Credentials(BaseModel):
    email: EmailStr
    password: str = Field(min_length=10, max_length=200)
    device: str = Field("", max_length=120)


class Refresh(BaseModel):
    refresh_token: str


def _throttle(request: Request, email: str) -> None:
    ip = request.client.host if request.client else "?"
    if not (security.login_limiter.allow(f"ip:{ip}") and security.login_limiter.allow(f"mail:{email}")):
        raise HTTPException(429, "Demasiados intentos. Espera unos minutos.")


@router.post("/auth/register", status_code=201)
async def register(body: Credentials, request: Request):
    email = body.email.lower()
    _throttle(request, email)
    if not get_settings().may_sign_up(email):
        raise HTTPException(403, "El registro está cerrado en este servidor.")
    hashed = await asyncio.to_thread(security.hash_password, body.password)
    async with Session() as db:
        user = User(email=email, password_hash=hashed, prefs={})
        db.add(user)
        try:
            await db.commit()
        except IntegrityError as e:
            raise HTTPException(409, "Ya existe una cuenta con ese correo.") from e
    return await security.issue_tokens(user.id, body.device)


@router.post("/auth/login")
async def login(body: Credentials, request: Request):
    email = body.email.lower()
    _throttle(request, email)
    async with Session() as db:
        user = await db.scalar(select(User).where(User.email == email))
    if not await asyncio.to_thread(security.verify_password, body.password, user.password_hash if user else None):
        raise HTTPException(401, "Correo o contraseña incorrectos.")
    return await security.issue_tokens(user.id, body.device)


@router.post("/auth/refresh")
async def refresh(body: Refresh):
    return await security.rotate_tokens(body.refresh_token)


@router.post("/auth/logout", status_code=204)
async def logout(user: User = Depends(current_user), sid: str = Depends(current_session)):
    async with Session() as db:
        await db.execute(delete(RefreshToken).where(RefreshToken.family == sid))
        await db.commit()
    await hub.kick(user.id, sid)


# --- Perfil y preferencias --------------------------------------------------


class Brain(BaseModel):
    provider: Literal["anthropic", "openai", "gemini"]
    model: str = Field(min_length=1, max_length=80, pattern=r"^[A-Za-z0-9._:\-]+$")


class Prefs(BaseModel):
    primary: Brain | None = None
    fallback: Brain | None = None
    effort: Literal["low", "medium", "high"] = "low"
    memory_enabled: bool = True
    live_voice: str = "destello"
    speech_voice: str = ""  # vacío: la predeterminada del servidor
    # auto: la mejor disponible (en directo, natural, dispositivo); natural: Fish Audio; device: la del dispositivo
    read_aloud: bool = True  # leer también las respuestas a mensajes escritos
    voice_mode: Literal["auto", "natural", "device"] = "auto"


def _prefs(user: User) -> dict:
    prefs = Prefs(**(user.prefs or {})).model_dump()
    if prefs["speech_voice"] not in speech.voices():
        prefs["speech_voice"] = next(iter(speech.voices()))
    return prefs


@router.get("/me")
async def me(user: User = Depends(current_user)):
    active = await registry.brains(user)
    if active:
        registry.preload(active[0][0])  # la app pide esto al abrirse: así el cerebro ya está listo al hablar
    return {
        "email": user.email, "prefs": _prefs(user), "voices": VOICES,
        "active_brains": [{"provider": p, "model": m, "provider_name": CATALOG[p]["name"]} for p, m in active],
        "live_voice_available": await registry.api_key(user.id, "openai") is not None,
        "speech": {"available": speech.available(), "voices": {k: v[0] for k, v in speech.voices().items()}},
        "integrations": {
            "web_search": bool(get_settings().tavily_api_key),
            "google_configured": google.configured(),
            "google_connected": await security.load_credential(user.id, google.KIND) is not None,
        },
        "usage": {"today_usd": round(await usage.spent_today(user.id), 4), "limit_usd": get_settings().daily_budget_usd},
    }


@router.patch("/me/prefs")
async def set_prefs(changes: dict, user: User = Depends(current_user)):
    unknown = set(changes) - set(Prefs.model_fields)
    if unknown:
        raise HTTPException(422, f"Preferencias desconocidas: {sorted(unknown)}")
    try:
        merged = Prefs(**{**(user.prefs or {}), **changes}).model_dump()
    except ValueError as e:
        raise HTTPException(422, "Valor de preferencia no válido.") from e
    if merged["live_voice"] not in VOICES or changes.get("speech_voice", "") not in {"", *speech.voices()}:
        raise HTTPException(422, "Esa voz no existe.")
    async with Session() as db:
        await db.execute(update(User).where(User.id == user.id).values(prefs=merged))
        await db.commit()
    return merged


class Speech(BaseModel):
    text: str = Field(min_length=1, max_length=1500)


@router.post("/speech")
async def speak(body: Speech, user: User = Depends(current_user)):
    """PCM de 16 bits, mono, 24 kHz."""
    if not speech.available():
        raise HTTPException(404, "Falta la clave de Fish Audio en el servidor.")
    if not security.speech_limiter.allow(user.id):
        raise HTTPException(429, "Demasiadas frases seguidas.")
    try:
        audio = await speech.synthesize(user.id, body.text, _prefs(user)["speech_voice"])
    except speech.SpeechError as e:
        raise HTTPException(502, str(e)) from e
    return Response(audio, media_type="application/octet-stream")


class Password(BaseModel):
    password: str


@router.post("/me/delete", status_code=204)
async def delete_account(body: Password, request: Request, user: User = Depends(current_user)):
    _throttle(request, user.email)
    if not await asyncio.to_thread(security.verify_password, body.password, user.password_hash):
        raise HTTPException(403, "Contraseña incorrecta.")
    await google.disconnect(user.id)
    await hub.kick(user.id)
    async with Session() as db:
        await db.execute(delete(User).where(User.id == user.id))
        await db.commit()


@router.get("/me/export")
async def export(user: User = Depends(current_user)):
    async with Session() as db:
        async def rows(model, *cols):
            return [{c: (v.isoformat() if hasattr(v := getattr(r, c), "isoformat") else v) for c in cols}
                    for r in await db.scalars(select(model).where(model.user_id == user.id))]
        return {
            "email": user.email, "exported_at": now().isoformat(), "prefs": _prefs(user),
            "memories": await rows(Memory, "id", "kind", "text", "importance", "source", "superseded_by", "created_at"),
            "conversations": await rows(Conversation, "id", "title", "summary", "created_at"),
            "messages": await rows(Message, "conversation_id", "role", "text", "meta", "created_at"),
            "tasks": await rows(Task, "id", "title", "notes", "due_at", "notify", "done"),
        }


@router.get("/usage")
async def usage_report(user: User = Depends(current_user)):
    async with Session() as db:
        rows = await db.execute(select(Usage.provider, Usage.model, Usage.purpose, func.sum(Usage.cost_usd), func.count())
                                .where(Usage.user_id == user.id, Usage.created_at >= now() - timedelta(days=30))
                                .group_by(Usage.provider, Usage.model, Usage.purpose))
        return [{"provider": p, "model": m, "purpose": u, "cost_usd": round(c, 4), "calls": n} for p, m, u, c, n in rows]


# --- Proveedores ------------------------------------------------------------


def _provider(name: str) -> str:
    if name not in CATALOG:
        raise HTTPException(404, "Proveedor desconocido.")
    return name


@router.get("/providers")
async def providers(user: User = Depends(current_user)):
    out = []
    for pid, p in CATALOG.items():
        own = await security.load_credential(user.id, f"llm:{pid}")
        out.append({"id": pid, "name": p["name"], "key_url": p["key_url"], "default": p["default"],
                    "key": "own" if own else "server" if getattr(get_settings(), f"{pid}_api_key") else None,
                    "key_hint": f"…{own[-4:]}" if own else None,
                    "models": [{"id": mid, "name": n, "about": about, "input_usd": i, "output_usd": o}
                               for mid, (n, about, i, _, o) in p["models"].items()]})
    return out


@router.get("/providers/recommend")
async def provider_recommend(priority: Literal["quality", "balance", "budget", "free"], live_voice: bool = True,
                             _: User = Depends(current_user)):
    return recommend(priority, live_voice)


class Key(BaseModel):
    key: str = Field(min_length=10, max_length=400, pattern=r"^\S+$")


@router.put("/providers/{name}/key")
async def set_key(name: str, body: Key, user: User = Depends(current_user)):
    """La clave se prueba con el proveedor antes de guardarla cifrada. Nunca se devuelve."""
    p = await registry.create(_provider(name), body.key)
    try:
        models = await p.list_models()
    except ProviderError as e:
        raise HTTPException(400 if e.auth else 502, str(e)) from e
    finally:
        await p.close()
    await security.store_credential(user.id, f"llm:{name}", body.key)
    return {"ok": True, "models_available": len(models)}


@router.delete("/providers/{name}/key", status_code=204)
async def remove_key(name: str, user: User = Depends(current_user)):
    await security.delete_credential(user.id, f"llm:{_provider(name)}")


@router.get("/providers/{name}/models")
async def live_models(name: str, user: User = Depends(current_user)):
    p = await registry.build(user.id, _provider(name))
    if p is None:
        raise HTTPException(409, "Falta la clave de ese proveedor.")
    try:
        return sorted(await p.list_models())
    except ProviderError as e:
        raise HTTPException(502, str(e)) from e
    finally:
        await p.close()


# --- Conversaciones ---------------------------------------------------------


@router.get("/conversations")
async def conversations(q: str = "", user: User = Depends(current_user)):
    async with Session() as db:
        stmt = select(Conversation).where(Conversation.user_id == user.id, Conversation.title != "")
        if q.strip():
            hit = select(Message.conversation_id).where(Message.user_id == user.id,
                                                        Message.text.icontains(q.strip(), autoescape=True))
            stmt = stmt.where(Conversation.id.in_(hit))
        rows = await db.scalars(stmt.order_by(Conversation.updated_at.desc()).limit(200))
        return [{"id": c.id, "title": c.title, "updated_at": c.updated_at} for c in rows]


async def _conversation(user: User, cid: str | None) -> Conversation | None:
    async with Session() as db:
        return await db.scalar(select(Conversation).where(Conversation.id == cid, Conversation.user_id == user.id))


@router.get("/conversations/{cid}")
async def conversation(cid: str, user: User = Depends(current_user)):
    if not (c := await _conversation(user, cid)):
        raise HTTPException(404, "No existe.")
    async with Session() as db:
        rows = await db.scalars(select(Message).where(Message.conversation_id == cid).order_by(Message.id))
        return {"id": c.id, "title": c.title, "messages": [
            {"role": m.role, "text": m.text, "meta": m.meta, "created_at": m.created_at} for m in rows]}


@router.delete("/conversations/{cid}", status_code=204)
async def delete_conversation(cid: str, user: User = Depends(current_user)):
    async with Session() as db:
        await db.execute(delete(Conversation).where(Conversation.id == cid, Conversation.user_id == user.id))
        await db.commit()


# --- Memoria ----------------------------------------------------------------


class MemoryIn(BaseModel):
    kind: Literal["profile", "preference", "project", "goal", "habit", "decision", "fact"]
    text: str = Field(min_length=2, max_length=1000)


def _memory(m: Memory) -> dict:
    return {"id": m.id, "kind": m.kind, "text": m.text, "source": m.source, "updated_at": m.updated_at, "uses": m.uses}


@router.get("/memories")
async def memories(user: User = Depends(current_user)):
    return [_memory(m) for m in await memory.list_memories(user.id)]


@router.post("/memories", status_code=201)
async def add_memory(body: MemoryIn, user: User = Depends(current_user)):
    return _memory(await memory.save(user.id, body.kind, body.text, importance=0.8, source="manual"))


@router.put("/memories/{mid}")
async def edit_memory(mid: str, body: MemoryIn, user: User = Depends(current_user)):
    if all(m.id != mid for m in await memory.list_memories(user.id)):
        raise HTTPException(404, "No existe.")
    return _memory(await memory.save(user.id, body.kind, body.text, importance=0.8, source="manual", replaces=mid))


@router.delete("/memories/{mid}", status_code=204)
async def delete_memory(mid: str, user: User = Depends(current_user)):
    if not await memory.forget(user.id, mid):
        raise HTTPException(404, "No existe.")


@router.delete("/memories", status_code=204)
async def delete_all_memories(user: User = Depends(current_user)):
    async with Session() as db:
        await db.execute(delete(Memory).where(Memory.user_id == user.id))
        await db.commit()


# --- Tareas -----------------------------------------------------------------


@router.get("/tasks")
async def tasks(user: User = Depends(current_user)):
    """La app lo consulta al abrirse para programar en el teléfono los avisos que falten."""
    async with Session() as db:
        rows = await db.scalars(select(Task).where(Task.user_id == user.id, Task.done.is_(False)).order_by(Task.due_at))
        return [{"id": t.id, "title": t.title, "notes": t.notes, "due_at": t.due_at, "notify": t.notify} for t in rows]


@router.post("/tasks/{tid}/done", status_code=204)
async def task_done(tid: str, user: User = Depends(current_user)):
    async with Session() as db:
        await db.execute(update(Task).where(Task.id == tid, Task.user_id == user.id).values(done=True))
        await db.commit()


# --- Google -----------------------------------------------------------------


@router.get("/google/connect")
async def google_connect(user: User = Depends(current_user)):
    if not google.configured():
        raise HTTPException(409, "Falta configurar el cliente OAuth de Google en el servidor.")
    return {"url": google.auth_url(user.id)}


@router.get("/google/callback", response_class=HTMLResponse, include_in_schema=False)
async def google_callback(state: str = "", code: str = "", error: str = ""):
    sealed = google.ticket(state, code) if code and not error else None
    if not sealed:
        return HTMLResponse("<meta charset=utf-8><p>La conexión se canceló o caducó. Vuelve a intentarlo desde Orvian.",
                            400)
    # El tique es base64 seguro para URL (Fernet): no necesita escaparse
    return HTMLResponse(f"""<!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width">
<title>Orvian</title><style>body{{background:#05060f;color:#e8eaff;font:17px system-ui;display:grid;place-items:center;
height:90vh;text-align:center}}a{{color:#a9b4ff}}</style><div><p>Cuenta autorizada.</p>
<p><a href="orvian://google?ticket={sealed}">Volver a Orvian para terminar</a></p></div>
<script>location.href="orvian://google?ticket={sealed}"</script>""", headers={"Referrer-Policy": "no-referrer",
                                                                             "Cache-Control": "no-store"})


class Ticket(BaseModel):
    ticket: str


@router.post("/google/complete", status_code=204)
async def google_complete(body: Ticket, user: User = Depends(current_user)):
    try:
        await google.complete(user.id, body.ticket)
    except ToolError as e:
        raise HTTPException(400, str(e)) from e


@router.delete("/google", status_code=204)
async def google_disconnect(user: User = Depends(current_user)):
    await google.disconnect(user.id)


# --- Canal en tiempo real ---------------------------------------------------


async def _open_conversation(user: User, cid: str | None) -> str:
    if cid and (c := await _conversation(user, cid)):
        return c.id
    async with Session() as db:
        c = Conversation(user_id=user.id)
        db.add(c)
        await db.commit()
        return c.id


@router.websocket("/ws")
async def realtime(ws: WebSocket):
    """Protocolo en docs/PROTOCOLO.md. El token va en el primer mensaje, nunca en la URL."""
    await ws.accept()
    try:
        first = await asyncio.wait_for(ws.receive_json(), 10)
        found = await security.user_from_access(str(first.get("token", ""))) if first.get("type") == "auth" else None
    except (TimeoutError, ValueError, AttributeError, WebSocketDisconnect):
        found = None
    if not found:
        try:
            # Algún proxy (Render) retiene el cierre unos 20 s: el aviso llega antes
            await ws.send_json({"type": "unauthorized"})
            await ws.close(4401)
        except (RuntimeError, WebSocketDisconnect):
            pass
        return
    user, sid = found
    hello = first.get("hello")
    conn = Connection(user.id, ws.send_json, hello if isinstance(hello, dict) else {}, sid, lambda: ws.close(4401))
    hub.add(conn)
    await conn.send({"type": "ready"})
    turn: asyncio.Task | None = None
    call: VoiceCall | None = None

    async def run_turn(text: str, cid: str | None, spoken: bool) -> None:
        try:
            async with Session() as db:
                fresh = await db.get(User, user.id)
            cid = await _open_conversation(fresh, cid)
            await conn.send({"type": "conversation", "id": cid})
            await agent.respond(fresh, conn, cid, text, conn.send, spoken=spoken)
        except agent.AgentError as e:
            await conn.send({"type": "error", "code": e.code, "message": str(e)})
        except asyncio.CancelledError:
            await conn.send({"type": "cancelled"})
            raise
        except Exception:
            log.exception("Fallo en un turno")
            await conn.send({"type": "error", "code": "internal", "message": "Ha ocurrido un error interno."})

    async def stop_turn() -> None:
        if turn and not turn.done():
            turn.cancel()
            await asyncio.wait([turn], timeout=5)

    try:
        while True:
            try:
                m = await ws.receive_json()
            except ValueError:
                continue
            kind = m.get("type") if isinstance(m, dict) else None
            if kind == "user_message":
                text = str(m.get("text", "")).strip()[:20000]
                if not text:
                    continue
                if not security.message_limiter.allow(user.id):
                    await conn.send({"type": "error", "code": "rate_limit", "message": "Vas muy rápido. Espera un momento."})
                    continue
                await stop_turn()
                turn = agent.spawn(run_turn(text, m.get("conversation_id"), m.get("spoken") is True))
            elif kind == "cancel":
                await stop_turn()
            elif kind == "result" and isinstance(m.get("result"), dict):
                conn.resolve(str(m.get("id")), m["result"])
            elif kind == "voice_start" and isinstance(m.get("sdp"), str):
                await stop_turn()
                if call:
                    await call.stop()
                async with Session() as db:
                    fresh = await db.get(User, user.id)
                cid = await _open_conversation(fresh, m.get("conversation_id"))
                await conn.send({"type": "conversation", "id": cid})
                call = VoiceCall(fresh, conn, cid)
                try:
                    await conn.send({"type": "voice_answer", "sdp": await call.start(m["sdp"])})
                except agent.AgentError as e:
                    call = None
                    await conn.send({"type": "error", "code": e.code, "message": str(e)})
            elif kind == "voice_stop" and call:
                ending, call = call, None
                agent.spawn(ending.stop())
            elif kind == "ping":
                await conn.send({"type": "pong"})
    except (WebSocketDisconnect, RuntimeError):
        pass
    finally:
        hub.remove(conn)
        if turn and not turn.done():
            turn.cancel()
        if call:
            agent.spawn(call.stop())
