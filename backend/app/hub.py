"""Conexiones en vivo con los dispositivos.

El agente corre en el servidor pero las acciones ocurren en el teléfono, así que hay que pedirlas y
esperar el resultado REAL. Si el teléfono no contesta, el estado es "unknown", nunca "done".
"""
import asyncio
from collections import defaultdict

from .db import new_id


class Connection:
    def __init__(self, user_id: str, send, hello: dict | None = None, session_id: str = "", kick=None):
        hello = hello or {}
        self.session_id = session_id
        self.kick = kick
        self.id = new_id()
        self.user_id = user_id
        self._send = send
        self._lock = asyncio.Lock()
        self._pending: dict[str, asyncio.Future] = {}
        self.platform: str = str(hello.get("platform", "desconocida"))[:20]
        self.timezone: str = str(hello.get("timezone", "UTC"))[:64]
        self.capabilities: set[str] = set(hello.get("capabilities") or [])
        self.unsupported: dict[str, str] = dict(hello.get("unsupported") or {})
        self.closed = False

    async def send(self, event: dict) -> None:
        if self.closed:
            return
        async with self._lock:
            try:
                await self._send(event)
            except Exception:  # el socket murió: el lector lo detectará y limpiará
                self.closed = True

    async def request(self, kind: str, payload: dict, timeout: float) -> dict:
        rid = new_id()
        fut = asyncio.get_running_loop().create_future()
        self._pending[rid] = fut
        try:
            await self.send({"type": kind, "id": rid, **payload})
            return await asyncio.wait_for(fut, timeout)
        except TimeoutError:
            await self.send({"type": "request_expired", "id": rid})
            return {"status": "unknown", "detail": "El dispositivo no respondió a tiempo.", "approved": False}
        finally:
            self._pending.pop(rid, None)

    def resolve(self, rid: str, result: dict) -> None:
        fut = self._pending.get(rid)
        if fut and not fut.done():
            fut.set_result(result)

    def close(self) -> None:
        self.closed = True
        for fut in self._pending.values():
            if not fut.done():
                fut.set_result({"status": "unknown", "detail": "El dispositivo se desconectó.", "approved": False})


class Hub:
    """En memoria: un solo proceso. Para varios, repartir por usuario o usar Redis pub/sub."""

    def __init__(self):
        self._by_user: dict[str, dict[str, Connection]] = defaultdict(dict)

    def add(self, c: Connection) -> None:
        self._by_user[c.user_id][c.id] = c

    def remove(self, c: Connection) -> None:
        c.close()
        self._by_user[c.user_id].pop(c.id, None)
        if not self._by_user[c.user_id]:
            del self._by_user[c.user_id]

    async def kick(self, user_id: str, session_id: str | None = None) -> None:
        """Al cerrar sesión o borrar la cuenta se cortan también las conexiones abiertas."""
        for c in list(self._by_user.get(user_id, {}).values()):
            if c.kick and session_id in (None, c.session_id):
                await c.kick()


hub = Hub()
