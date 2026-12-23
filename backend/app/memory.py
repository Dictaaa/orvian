"""Memoria personal.

- Corto plazo: ventana de mensajes recientes + resumen acumulado de lo anterior (por conversación).
- Largo plazo: hechos atómicos (`Memory`) extraídos tras cada turno. El extractor ve los recuerdos
  parecidos y decide añadir, corregir o borrar, de modo que no se acumulan duplicados ni contradicciones.
- Recuperación: híbrida (semántica si hay embeddings + léxica + importancia + actualidad).
Todas las consultas filtran por user_id.
"""
import json
import logging
import math
import re
import unicodedata
from collections import Counter

import numpy as np
from sqlalchemy import select, update

from . import usage
from .db import Conversation, Memory, Message, Session, User, now
from .providers import registry
from .providers.base import Finished, Msg, ProviderError, Request
from .providers.catalog import CATALOG

log = logging.getLogger(__name__)

KINDS = {
    "profile": "Quién es: nombre, trabajo, familia, ubicación",
    "preference": "Gustos y forma de hacer las cosas",
    "project": "Proyectos en curso y su estado",
    "goal": "Objetivos",
    "habit": "Hábitos y rutinas",
    "decision": "Decisiones importantes y sus motivos",
    "fact": "Otros datos útiles a futuro",
}
WINDOW_MAX = 40  # al superarla se resume
WINDOW_KEEP = 16  # mensajes que se conservan literales

_STOP = set("a al ante con como cual cuando de del desde donde el ella en entre es esa ese eso esta este esto fue ha "
            "hay la las le les lo los mas me mi mis muy no nos o para pero por porque que quien se ser si sin sobre son "
            "su sus te tu tus un una uno y ya yo recuerdas hablamos dije the and of to in is it my for on with".split())


def tokens(text: str) -> list[str]:
    plain = "".join(c for c in unicodedata.normalize("NFD", text.lower()) if unicodedata.category(c) != "Mn")
    # Recortar a 6 letras empareja plurales y conjugaciones frecuentes en español
    return [w[:6] for w in re.findall(r"[a-z0-9]+", plain) if len(w) > 1 and w not in _STOP]


def lexical_scores(query: str, docs: list[str]) -> list[float]:
    """Coincidencia ponderada por rareza, normalizada a 0..1."""
    q = set(tokens(query))
    sets = [set(tokens(d)) for d in docs]
    if not q or not docs:
        return [0.0] * len(docs)
    df = Counter(t for s in sets for t in s & q)
    weight = {t: math.log(1 + len(docs) / df[t]) for t in df}
    total = sum(weight.values()) or 1.0
    return [sum(weight[t] for t in s & q) / total for s in sets]


async def _embed(user_id: str, texts: list[str]) -> tuple[str, list[list[float]]] | None:
    p = await registry.embedder(user_id)
    if p is None:
        return None
    try:
        return await p.embed(texts)
    except ProviderError as e:
        log.warning("Embeddings no disponibles: %s", e)
        return None
    finally:
        await p.close()


async def list_memories(user_id: str) -> list[Memory]:
    async with Session() as db:
        return list(await db.scalars(select(Memory).where(Memory.user_id == user_id, Memory.superseded_by.is_(None))
                                     .order_by(Memory.updated_at.desc())))


async def retrieve(user_id: str, query: str, k: int = 8, include_core: bool = True) -> list[Memory]:
    rows = await list_memories(user_id)
    if not rows:
        return []
    lex = lexical_scores(query, [m.text for m in rows])
    sem = [0.0] * len(rows)
    if any(m.embedding for m in rows) and (emb := await _embed(user_id, [query])):
        model, [q] = emb
        qv = np.asarray(q, dtype=np.float32)
        qv /= np.linalg.norm(qv) or 1
        for i, m in enumerate(rows):
            if m.embedding and m.embedding_model == model:
                sem[i] = max(0.0, float(np.frombuffer(m.embedding, dtype=np.float32) @ qv))
    t = now()
    scored = []
    for m, lx, sm in zip(rows, lex, sem, strict=True):
        # Relevante si coincide en palabras o en significado; el perfil acompaña siempre
        core = include_core and m.kind == "profile"
        if not (lx > 0 or sm > 0.28 or core):
            continue
        recency = math.exp(-(t - m.updated_at).days / 90)
        scored.append((0.55 * sm + 0.3 * lx + 0.1 * m.importance + 0.05 * recency + (0.15 if core else 0), m))
    top = [m for _, m in sorted(scored, key=lambda x: -x[0])[:k]]
    if top:
        async with Session() as db:
            await db.execute(update(Memory).where(Memory.user_id == user_id, Memory.id.in_([m.id for m in top]))
                             .values(uses=Memory.uses + 1))
            await db.commit()
    return top


async def save(user_id: str, kind: str, text: str, *, importance: float = 0.5, source: str = "auto",
               conversation_id: str | None = None, replaces: str | None = None) -> Memory:
    text = text.strip()[:1000]
    emb = await _embed(user_id, [text])
    vec = None
    if emb:
        v = np.asarray(emb[1][0], dtype=np.float32)
        vec = (v / (np.linalg.norm(v) or 1)).tobytes()
    m = Memory(user_id=user_id, kind=kind if kind in KINDS else "fact", text=text,
               importance=min(1.0, max(0.0, importance)), source=source, conversation_id=conversation_id,
               embedding=vec, embedding_model=emb[0] if emb else "")
    async with Session() as db:
        db.add(m)
        await db.flush()
        if replaces:
            await db.execute(update(Memory).where(Memory.id == replaces, Memory.user_id == user_id)
                             .values(superseded_by=m.id))
        await db.commit()
    return m


async def forget(user_id: str, memory_id: str) -> bool:
    """Borra el recuerdo y también las versiones antiguas que sustituyó: olvidar es olvidar."""
    async with Session() as db:
        m = await db.scalar(select(Memory).where(Memory.id == memory_id, Memory.user_id == user_id))
        if not m:
            return False
        pending = [m]
        while pending:
            cur = pending.pop()
            pending += list(await db.scalars(select(Memory).where(Memory.superseded_by == cur.id,
                                                                  Memory.user_id == user_id)))
            await db.delete(cur)
        await db.commit()
    return True


async def search_history(user_id: str, query: str, k: int = 8, exclude: str | None = None) -> list[dict]:
    """Busca en conversaciones anteriores y devuelve cada acierto como pregunta y respuesta."""
    async with Session() as db:
        stmt = (select(Message, Conversation.title).join(Conversation, Conversation.id == Message.conversation_id)
                .where(Message.user_id == user_id))
        if exclude:
            stmt = stmt.where(Message.conversation_id != exclude)
        rows = list(reversed((await db.execute(stmt.order_by(Message.id.desc()).limit(3000))).all()))
    scores = lexical_scores(query, [f"{t} {m.text}" for m, t in rows])
    best = sorted((i for i, s in enumerate(scores) if s > 0.15), key=lambda i: (-scores[i], -i))
    by_conv: dict[str, list[Message]] = {}
    for m, _ in rows:
        by_conv.setdefault(m.conversation_id, []).append(m)
    out, shown = [], set()
    for i in best:
        m, title = rows[i]
        if m.id in shown:
            continue
        if len(out) == k:
            break
        conv = by_conv[m.conversation_id]
        j = conv.index(m)
        if m.role == "assistant" and j > 0:  # una respuesta sin su pregunta no se entiende
            j -= 1
        shown.update(x.id for x in conv[j:j + 2])
        out.append({"date": m.created_at.isoformat(timespec="minutes"), "conversation": title,
                    "excerpt": [{"role": x.role, "text": x.text[:500]} for x in conv[j:j + 2]]})
    return out


# --- Trabajo en segundo plano con el modelo rápido -------------------------

async def _complete(user: User, purpose: str, system: str, prompt: str) -> str | None:
    options = await registry.brains(user)
    if not options or await usage.over_budget(user.id):
        return None
    name = options[0][0]
    model = CATALOG[name]["fast"]
    p = await registry.build(user.id, name)
    try:
        async for ev in p.stream(Request(model, system, [Msg("user", prompt)], effort="low", max_tokens=8000)):
            if isinstance(ev, Finished):
                await usage.record(user.id, name, model, purpose, ev)
                return None if ev.refused or ev.truncated else ev.message.text
    except ProviderError as e:
        log.warning("Tarea de memoria omitida: %s", e)
    finally:
        await p.close()
    return None


def _json(text: str) -> dict:
    start, end = text.find("{"), text.rfind("}")
    try:
        value = json.loads(text[start:end + 1])
        return value if isinstance(value, dict) else {}
    except json.JSONDecodeError:
        return {}


_EXTRACT = f"""Mantienes la memoria a largo plazo de un asistente personal. Lee el último intercambio y decide qué merece \
recordarse dentro de meses sobre el usuario.

Guarda solo lo que el usuario dijo o confirmó de sí mismo, en frases autónomas en tercera persona ("Prefiere reuniones \
por la mañana"), con fechas absolutas. Tipos: {json.dumps(KINDS, ensure_ascii=False)}.
No guardes: peticiones puntuales, contenido de webs o correos, opiniones del asistente, contraseñas, números de tarjeta o \
documentos, ni datos de salud, religión, política o sexualidad salvo que el usuario pida expresamente recordarlos.
Si un dato cambia uno existente usa "update" con su número; si el usuario pide olvidarlo o deja de ser cierto, "delete".
La mayoría de intercambios no aportan nada: devuelve entonces una lista vacía.

Responde solo con JSON: {{"operations": [{{"op": "add|update|delete", "n": 1, "kind": "...", "text": "...", \
"importance": 0.0}}]}}"""


async def learn(user: User, conversation_id: str, user_text: str, assistant_text: str) -> list[str]:
    if (user.prefs or {}).get("memory_enabled", True) is False or len(user_text) < 8:
        return []
    known = await retrieve(user.id, user_text, k=12)
    prompt = (f"Fecha: {now().date()}\n\nRecuerdos relacionados:\n"
              + ("\n".join(f"{i}. [{m.kind}] {m.text}" for i, m in enumerate(known, 1)) or "(ninguno)")
              + f"\n\nIntercambio:\nUsuario: {user_text[:4000]}\nAsistente: {assistant_text[:2000]}")
    raw = await _complete(user, "memory", _EXTRACT, prompt)
    changed = []
    ops = _json(raw).get("operations") if raw else None
    for op in (ops if isinstance(ops, list) else [])[:6]:
        if not isinstance(op, dict):
            continue
        n = op.get("n")
        target = known[n - 1] if isinstance(n, int) and 0 < n <= len(known) else None
        text = str(op.get("text") or "").strip()
        try:
            importance = float(op.get("importance", 0.5))
        except (TypeError, ValueError):
            importance = 0.5
        if op.get("op") == "delete" and target:
            await forget(user.id, target.id)
            changed.append(f"Olvidado: {target.text}")
        elif op.get("op") in ("add", "update") and text:
            if op["op"] == "update" and target is None:
                continue
            await save(user.id, str(op.get("kind")), text, importance=importance, conversation_id=conversation_id,
                       replaces=target.id if op["op"] == "update" else None)
            changed.append(text)
    return changed


async def window(conversation_id: str) -> tuple[str, list[Message]]:
    async with Session() as db:
        c = await db.get(Conversation, conversation_id)
        rows = await db.scalars(select(Message).where(Message.conversation_id == conversation_id,
                                                      Message.id > c.summarized_upto).order_by(Message.id))
        return c.summary, list(rows)


async def compact(user: User, conversation_id: str) -> None:
    summary, rows = await window(conversation_id)
    if len(rows) <= WINDOW_MAX:
        return
    old = rows[:-WINDOW_KEEP]
    prompt = (f"Resumen anterior:\n{summary or '(ninguno)'}\n\nMensajes nuevos:\n"
              + "\n".join(f"{m.role}: {m.text[:1500]}" for m in old))
    text = await _complete(user, "summary",
                           "Actualiza el resumen de una conversación entre un usuario y su asistente. Conserva "
                           "decisiones, datos concretos, asuntos pendientes y tono. Máximo 300 palabras, sin preámbulos.",
                           prompt)
    if text:
        async with Session() as db:
            await db.execute(update(Conversation).where(Conversation.id == conversation_id)
                             .values(summary=text, summarized_upto=old[-1].id))
            await db.commit()
