"""Resuelve qué cerebro usa cada usuario. La clave propia del usuario tiene prioridad sobre la del servidor.

Los SDK pesan y en un servidor gratuito tardan mucho en cargar: solo se importa el del proveedor que se usa, y fuera del
bucle principal para no detener las demás conexiones.
"""
import asyncio
from functools import partial
from importlib import import_module

from ..config import get_settings
from ..db import User
from ..security import load_credential
from .base import LLMProvider
from .catalog import CATALOG


def _create(module: str, cls: str, key: str) -> LLMProvider:
    return getattr(import_module(f".{module}", __package__), cls)(key)


PROVIDERS = {
    "anthropic": partial(_create, "anthropic_provider", "AnthropicProvider"),
    "openai": partial(_create, "openai_provider", "OpenAIProvider"),
    "gemini": partial(_create, "gemini_provider", "GeminiProvider"),
}
_tasks: set[asyncio.Task] = set()


async def create(provider: str, key: str) -> LLMProvider:
    if isinstance(PROVIDERS[provider], partial):
        await asyncio.to_thread(import_module, f".{provider}_provider", __package__)
    return PROVIDERS[provider](key)


def preload(provider: str) -> None:
    """Empieza a cargarlo sin esperar; quien lo necesite antes de acabar esperará a esta misma carga."""
    task = asyncio.create_task(asyncio.to_thread(import_module, f".{provider}_provider", __package__))
    _tasks.add(task)
    task.add_done_callback(_tasks.discard)


async def api_key(user_id: str, provider: str) -> str | None:
    return await load_credential(user_id, f"llm:{provider}") or getattr(get_settings(), f"{provider}_api_key") or None


async def build(user_id: str, provider: str) -> LLMProvider | None:
    key = await api_key(user_id, provider)
    return await create(provider, key) if key else None


async def brains(user: User) -> list[tuple[str, str]]:
    """[(proveedor, modelo)] en orden: principal y alternativo, solo los que tienen clave."""
    out = []
    for slot in ("primary", "fallback"):
        choice = (user.prefs or {}).get(slot) or {}
        p = choice.get("provider")
        if p in PROVIDERS and await api_key(user.id, p):
            out.append((p, choice.get("model") or CATALOG[p]["default"]))
    if not out:
        for p in PROVIDERS:
            if await api_key(user.id, p):
                return [(p, CATALOG[p]["default"])]
    return out


async def embedder(user_id: str) -> LLMProvider | None:
    return await build(user_id, "openai")
