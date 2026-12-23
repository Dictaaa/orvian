"""Memoria, tareas y recordatorios."""
from datetime import datetime, timedelta
from zoneinfo import ZoneInfo

from sqlalchemy import select

from .. import memory
from ..db import Session, Task, now
from .base import Context, ToolError, obj, s, tool


def zone(ctx: Context) -> ZoneInfo:
    try:
        return ZoneInfo(ctx.conn.timezone)
    except (KeyError, ValueError, OSError):
        return ZoneInfo("UTC")


def parse_local(ctx: Context, value: str) -> datetime:
    try:
        d = datetime.fromisoformat(value)
    except ValueError as e:
        raise ToolError(f"Fecha no válida: {value}. Usa el formato 2026-01-31T10:00.") from e
    return d if d.tzinfo else d.replace(tzinfo=zone(ctx))


async def _memory_on(ctx: Context):
    return (ctx.user.prefs or {}).get("memory_enabled", True) is not False


@tool("remember", "Guarda algo que el usuario pide recordar expresamente. Lo demás se aprende solo.",
      obj(["text", "kind"], text=s("Frase autónoma en tercera persona"),
          kind=s("Tipo", enum=list(memory.KINDS)),
          replaces=s("id del recuerdo que corrige, si lo hay")), "Guardando en la memoria", _memory_on)
async def remember(ctx: Context, a: dict):
    m = await memory.save(ctx.user.id, a["kind"], a["text"], importance=0.8, source="explicit",
                          conversation_id=ctx.conversation_id, replaces=a.get("replaces"))
    return {"saved": True, "id": m.id}


@tool("recall", "Busca en la memoria y en conversaciones anteriores. Úsala siempre que el usuario aluda a algo pasado "
      "que no veas en el contexto («¿recuerdas...?», «mi proyecto»).",
      obj(["query"], query=s("Tema a recuperar, con palabras clave")), "Haciendo memoria")
async def recall(ctx: Context, a: dict):
    mems = await memory.retrieve(ctx.user.id, a["query"], k=10, include_core=False)
    past = await memory.search_history(ctx.user.id, a["query"], exclude=ctx.conversation_id)
    if not mems and not past:
        return "No hay nada guardado sobre eso."
    return {"memories": [{"id": m.id, "kind": m.kind, "text": m.text, "date": str(m.updated_at.date())} for m in mems],
            "past_conversations": past}


@tool("forget", "Borra definitivamente un recuerdo. Obtén antes su id con recall.",
      obj(["memory_id"], memory_id=s("id del recuerdo")), "Olvidando")
async def forget(ctx: Context, a: dict):
    m = next((m for m in await memory.list_memories(ctx.user.id) if m.id == a["memory_id"]), None)
    if not m:
        raise ToolError("Ese recuerdo no existe.")
    if not await ctx.confirm("Olvidar este recuerdo", [m.text]):
        return "El usuario no lo confirmó. No se ha borrado."
    await memory.forget(ctx.user.id, m.id)
    return "Borrado."


def _task(ctx: Context, t: Task) -> dict:
    return {"id": t.id, "title": t.title, "notes": t.notes, "done": t.done, "reminder": t.notify,
            "due": t.due_at.astimezone(zone(ctx)).isoformat(timespec="minutes") if t.due_at else None}


@tool("create_task", "Crea una tarea pendiente. Con remind=true y due, el teléfono avisará a esa hora aunque la app esté "
      "cerrada.",
      obj(["title"], title=s("Qué hay que hacer"), notes=s("Detalles"), due=s("Fecha y hora local, 2026-01-31T10:00"),
          remind={"type": "boolean", "description": "Avisar con una notificación"}), "Anotando")
async def create_task(ctx: Context, a: dict):
    due = parse_local(ctx, a["due"]) if a.get("due") else None
    remind = bool(a.get("remind"))
    if remind and not due:
        raise ToolError("Un recordatorio necesita fecha y hora.")
    if remind and due <= now():
        raise ToolError("Esa hora ya pasó.")
    t = Task(user_id=ctx.user.id, title=a["title"][:300], notes=a.get("notes", ""), due_at=due, notify=remind)
    async with Session() as db:
        db.add(t)
        await db.commit()
    out = _task(ctx, t)
    if remind:
        out["phone"] = await schedule(ctx, t)
    return out


async def schedule(ctx: Context, t: Task) -> dict:
    if "schedule_notification" not in ctx.conn.capabilities:
        return {"status": "failed", "detail": "Guardado, pero este dispositivo no puede programar avisos. Se programará "
                                              "al abrir la app en el teléfono."}
    return await ctx.conn.request("device_action", {
        "action": "schedule_notification", "label": "Programando el aviso",
        "params": {"task_id": t.id, "title": t.title, "body": t.notes, "at": t.due_at.isoformat()}}, timeout=60)


@tool("list_tasks", "Consulta tareas y recordatorios pendientes.",
      obj(days={"type": "integer", "description": "Solo las que vencen en los próximos N días"}), "Revisando tus tareas")
async def list_tasks(ctx: Context, a: dict):
    async with Session() as db:
        q = select(Task).where(Task.user_id == ctx.user.id, Task.done.is_(False))
        if a.get("days"):
            q = q.where(Task.due_at <= now() + timedelta(days=min(int(a["days"]), 3650)))
        rows = await db.scalars(q.order_by(Task.due_at.is_(None), Task.due_at).limit(100))
        return [_task(ctx, t) for t in rows] or "No hay tareas pendientes."


@tool("complete_task", "Marca una tarea o recordatorio como hecho y cancela su aviso.",
      obj(["task_id"], task_id=s("id de la tarea")), "Actualizando tus tareas")
async def complete_task(ctx: Context, a: dict):
    async with Session() as db:
        t = await db.scalar(select(Task).where(Task.id == a["task_id"], Task.user_id == ctx.user.id))
        if not t:
            raise ToolError("Esa tarea no existe.")
        t.done = True
        await db.commit()
    if t.notify and "schedule_notification" in ctx.conn.capabilities:
        await ctx.conn.request("device_action", {"action": "cancel_notification", "label": "Cancelando el aviso",
                                                 "params": {"task_id": t.id}}, timeout=20)
    return "Hecho."
