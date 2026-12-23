from collections.abc import Awaitable, Callable
from dataclasses import dataclass, field

from ..db import User
from ..hub import Connection
from ..providers.base import ToolSpec


@dataclass
class Context:
    user: User
    conn: Connection
    conversation_id: str
    # URLs vistas en este turno o escritas por el usuario. Leer o abrir cualquier otra se rechaza: así una
    # página maliciosa no puede hacer que el agente filtre datos personales dentro de una dirección inventada.
    known_urls: set[str] = field(default_factory=set)
    sources: list[dict] = field(default_factory=list)
    actions: list[dict] = field(default_factory=list)

    async def confirm(self, title: str, details: list[str]) -> bool:
        r = await self.conn.request("confirm", {"title": title, "details": details}, timeout=120)
        return r.get("approved") is True

    def add_source(self, title: str, url: str, kind: str = "web", **extra) -> None:
        self.known_urls.add(url)
        if all(s["url"] != url for s in self.sources):
            self.sources.append({"title": title, "url": url, "kind": kind, **extra})


class ToolError(Exception):
    """Fallo esperable: el texto llega al modelo para que lo explique con sinceridad."""


@dataclass
class Tool:
    spec: ToolSpec
    run: Callable[[Context, dict], Awaitable[object]]
    label: str  # lo que ve el usuario mientras se ejecuta
    available: Callable[[Context], Awaitable[bool]]


REGISTRY: dict[str, Tool] = {}


async def _always(_: Context) -> bool:
    return True


def obj(required: list[str] | None = None, **props) -> dict:
    return {"type": "object", "properties": props, "required": required or [], "additionalProperties": False}


def s(description: str, **extra) -> dict:
    return {"type": "string", "description": description, **extra}


def tool(name: str, description: str, schema: dict, label: str, available=_always):
    def deco(fn):
        REGISTRY[name] = Tool(ToolSpec(name, description, schema), fn, label, available)
        return fn
    return deco
