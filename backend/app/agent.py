"""Orquestador: contexto → modelo → herramientas → modelo... hasta responder. No conoce ningún proveedor."""
import asyncio
import json
import logging
import re
from collections.abc import Awaitable, Callable
from datetime import datetime

from sqlalchemy import update

from . import memory, persona, usage
from .config import get_settings
from .db import Conversation, Message, Session, User, now
from .hub import Connection
from .providers import registry
from .providers.base import Finished, Msg, ProviderError, Request, TextDelta, ToolResult
from .providers.catalog import CATALOG
from .tools import device, google, hermes, personal, web  # noqa: F401  (registran sus herramientas)
from .tools.base import REGISTRY, Context, ToolError

log = logging.getLogger(__name__)
Emit = Callable[[dict], Awaitable[None]]
_URL = re.compile(r"https?://[^\s<>\"')\]]+")
_background: set[asyncio.Task] = set()


class AgentError(Exception):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


def spawn(coro) -> asyncio.Task:
    t = asyncio.create_task(coro)
    _background.add(t)

    def done(t: asyncio.Task):
        _background.discard(t)
        if not t.cancelled() and t.exception():
            log.error("Tarea en segundo plano fallida", exc_info=t.exception())

    t.add_done_callback(done)
    return t


async def add_message(user_id: str, conversation_id: str, role: str, text: str, meta: dict | None = None) -> None:
    async with Session() as db:
        db.add(Message(user_id=user_id, conversation_id=conversation_id, role=role, text=text, meta=meta or {}))
        values = {"updated_at": now()}
        c = await db.get(Conversation, conversation_id)
        if role == "user" and not c.title:
            values["title"] = " ".join(text.split())[:80]
        await db.execute(update(Conversation).where(Conversation.id == conversation_id).values(**values))
        await db.commit()


async def _context_block(ctx: Context, query: str) -> str:
    local = datetime.now(personal.zone(ctx))
    days = ["lunes", "martes", "miércoles", "jueves", "viernes", "sábado", "domingo"]
    lines = [f"Ahora: {days[local.weekday()]} {local:%Y-%m-%d %H:%M} ({ctx.conn.timezone})",
             f"Dispositivo: {ctx.conn.platform}"]
    if ctx.conn.unsupported:
        lines.append("No disponible en este dispositivo: "
                     + "; ".join(f"{k}: {v}" for k, v in sorted(ctx.conn.unsupported.items())))
    if not await REGISTRY["web_search"].available(ctx):
        lines.append("Sin conexión a Internet: falta configurar el buscador en el servidor.")
    if not await REGISTRY["calendar_list"].available(ctx):
        lines.append("Google Calendar y Gmail no están conectados (se conectan en Configuración).")
    if (ctx.user.prefs or {}).get("memory_enabled", True) is not False:
        mems = await memory.retrieve(ctx.user.id, query)
        if mems:
            lines.append("Recuerdas del usuario:\n" + "\n".join(f"- {m.text}" for m in mems))
    return "<contexto>\n" + "\n".join(lines) + "\n</contexto>"


def _history(rows: list[Message]) -> list[Msg]:
    """Une mensajes seguidos del mismo autor y empieza siempre por el usuario."""
    out: list[Msg] = []
    for r in rows:
        if out and out[-1].role == r.role:
            out[-1].text += "\n" + r.text
        elif out or r.role == "user":
            out.append(Msg(r.role, r.text))
    return out


async def _run_tool(ctx: Context, call, offered: set[str], emit: Emit) -> ToolResult:
    t = REGISTRY.get(call.name) if call.name in offered else None
    if t is None:
        return ToolResult(call.id, call.name, "Esa herramienta no está disponible.", True)
    missing = [k for k in t.spec.schema["required"] if call.args.get(k) in (None, "")]
    unknown = [k for k in call.args if k not in t.spec.schema["properties"]]
    if missing or unknown:
        return ToolResult(call.id, call.name, f"Argumentos no válidos. Faltan: {missing}. Sobran: {unknown}.", True)
    await emit({"type": "tool", "name": call.name, "label": t.label, "state": "start"})
    ok = True
    try:
        out = await t.run(ctx, call.args)
        text = out if isinstance(out, str) else json.dumps(out, ensure_ascii=False, default=str)
    except ToolError as e:
        ok, text = False, str(e)
    except Exception:
        log.exception("Fallo en la herramienta %s", call.name)
        ok, text = False, "Error interno de la herramienta. La acción puede no haberse realizado."
    await emit({"type": "tool", "name": call.name, "label": t.label, "state": "done" if ok else "error"})
    return ToolResult(call.id, call.name, text, not ok)


async def _step(user: User, brains: list[tuple[str, str]], system: str, messages: list[Msg], tools, effort: str,
                emit: Emit) -> tuple[str, str, Finished]:
    """Una llamada al modelo. Si el principal falla antes de decir nada, continúa el alternativo."""
    error = None
    while brains:
        name, model = brains[0]
        provider = await registry.build(user.id, name)
        spoke = False
        try:
            if provider is None:
                raise ProviderError(f"Falta la clave de {CATALOG[name]['name']}.", auth=True)
            async for ev in provider.stream(Request(model, system, messages, tools, effort)):
                if isinstance(ev, TextDelta):
                    spoke = True
                    await emit({"type": "delta", "text": ev.text})
                else:
                    await usage.record(user.id, name, model, "chat", ev)
                    return name, model, ev
            raise ProviderError("El proveedor cerró la respuesta sin terminar.")
        except ProviderError as e:
            log.warning("Proveedor %s: %s", name, e)
            error = e
            if spoke or len(brains) == 1:
                break
            brains.pop(0)
            await emit({"type": "provider_switched", "from": name, "to": brains[0][0], "reason": str(e)})
        finally:
            if provider:
                await provider.close()
    raise AgentError("provider_auth" if error.auth else "provider_error", str(error))


async def respond(user: User, conn: Connection, conversation_id: str, text: str, emit: Emit, *, spoken: bool = False,
                  save: bool = True) -> str:
    """`save=False` cuando la voz en directo guarda por su cuenta la transcripción."""
    if await usage.over_budget(user.id):
        raise AgentError("budget", "Has alcanzado el límite de gasto de hoy. Puedes ampliarlo en el servidor.")
    brains = await registry.brains(user)
    if not brains:
        raise AgentError("no_provider", "Aún no hay ningún proveedor de IA configurado.")

    summary, rows = await memory.window(conversation_id)
    ctx = Context(user, conn, conversation_id)
    for r in rows:
        ctx.known_urls.update(src["url"] for src in (r.meta or {}).get("sources", []))
        if r.role == "user":
            ctx.known_urls.update(_URL.findall(r.text))
    ctx.known_urls.update(u.rstrip(".,;:") for u in _URL.findall(text))
    if save:
        await add_message(user.id, conversation_id, "user", text)

    context = await _context_block(ctx, text)
    if summary:
        context += f"\n<resumen_conversacion>\n{summary}\n</resumen_conversacion>"
    messages = _history(rows)
    ask = f"{context}\n\n{text}" + (f"\n\n<formato>{persona.SPOKEN}</formato>" if spoken else "")
    if messages and messages[-1].role == "user":
        messages[-1].text += "\n" + ask
    else:
        messages.append(Msg("user", ask))

    # El catálogo de herramientas queda fijo durante todo el turno
    tools = [t.spec for t in REGISTRY.values() if await t.available(ctx)]
    offered = {t.name for t in tools}
    effort = (user.prefs or {}).get("effort", "low")
    said: list[str] = []
    name = model = ""

    async def out(event: dict) -> None:
        if event["type"] == "delta":
            said.append(event["text"])
        await emit(event)

    try:
        for _ in range(get_settings().max_agent_steps):
            await emit({"type": "status", "state": "thinking"})
            name, model, fin = await _step(user, brains, persona.SYSTEM, messages, tools, effort, out)
            if fin.refused and not fin.message.text.strip():
                raise AgentError("refused", "El modelo ha rechazado responder a esa petición.")
            if not fin.message.calls:
                if fin.truncated:
                    await emit({"type": "notice", "text": "La respuesta quedó cortada por longitud."})
                break
            messages.append(fin.message)
            if fin.message.text.strip():
                await out({"type": "delta", "text": "\n\n"})
            # En serie: las acciones del teléfono y las confirmaciones no deben pisarse
            results = [await _run_tool(ctx, c, offered, emit) for c in fin.message.calls]
            messages.append(Msg("tool", results=results))
            if await usage.over_budget(user.id):
                raise AgentError("budget", "Se alcanzó el límite de gasto de hoy a mitad de la tarea.")
        else:
            await emit({"type": "notice", "text": "La tarea era demasiado larga y se detuvo antes de terminar."})
    finally:
        # También si se interrumpe: lo ya dicho y hecho debe constar en el historial
        reply = "".join(said).strip()
        meta = {"sources": ctx.sources, "actions": ctx.actions, "provider": name, "model": model}
        if save and (reply or ctx.actions):
            await asyncio.shield(add_message(user.id, conversation_id, "assistant", reply or "(acción realizada)", meta))

    await emit({"type": "done", "text": reply, "sources": ctx.sources, "actions": ctx.actions,
                "provider": name, "model": model})
    if save:
        spawn(after_turn(user, conversation_id, text, reply, emit))
    return reply


async def after_turn(user: User, conversation_id: str, text: str, reply: str, emit: Emit) -> None:
    learned = await memory.learn(user, conversation_id, text, reply)
    if learned:
        await emit({"type": "memory_updated", "items": learned})
    await memory.compact(user, conversation_id)
