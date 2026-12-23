"""Voz en directo: GPT-Live conversa (turnos, silencios, interrupciones) y nuestro agente piensa.

El audio va del teléfono a OpenAI por WebRTC. La clave nunca sale del servidor: este intercambia el SDP y se
une a la misma sesión por un segundo canal ("sideband") para recibir transcripciones y peticiones delegadas.
Cada petición la resuelve `agent.respond` con el cerebro que el usuario haya elegido.
"""
import asyncio
import logging
import time
from importlib import import_module
from typing import Any

from . import agent, memory, persona, usage
from .config import get_settings
from .db import User
from .hub import Connection
from .providers import registry
from .providers.catalog import LIVE_MODEL

log = logging.getLogger(__name__)

VOICES = {
    "destello": "Destello · español de México",
    "lino": "Lino · español de España",
    "compas": "Compás · español de Argentina",
    "hornero": "Hornero · español de Argentina",
    "vesper": "Vesper · inglés británico",
}


def chunks(text: str, size: int = 1200) -> list[str]:
    """Cada envío admite 500 tokens; se corta por frases."""
    out, cur = [], ""
    for part in text.replace("\n", " ").split(". "):
        part = part.strip()
        while len(part) > size:
            out.append(part[:size])
            part = part[size:]
        if len(cur) + len(part) + 2 > size and cur:
            out.append(cur)
            cur = ""
        cur = f"{cur}. {part}" if cur else part
    return [c for c in [*out, cur] if c.strip()]


class VoiceCall:
    def __init__(self, user: User, conn: Connection, conversation_id: str):
        self.user, self.conn, self.conversation_id = user, conn, conversation_id
        self._client: Any = None
        self._side = None
        self._task: asyncio.Task | None = None
        self._role = ""
        self._text = ""
        self._last_user = ""
        self._heard: list[str] = []
        self._said: list[str] = []
        self._meta: dict = {}
        self._work = asyncio.Lock()  # las delegaciones se atienden en orden
        self._jobs: set[asyncio.Task] = set()
        self._started = 0.0
        self._billed: float | None = None

    async def start(self, sdp: str) -> str:
        key = await registry.api_key(self.user.id, "openai")
        if not key:
            raise agent.AgentError("voice_unavailable", "La voz en directo necesita una clave de OpenAI.")
        if await usage.over_budget(self.user.id):
            raise agent.AgentError("budget", "Has alcanzado el límite de gasto de hoy.")
        openai = await asyncio.to_thread(import_module, "openai")  # pesa: solo se carga al usarlo
        self._client = openai.AsyncOpenAI(api_key=key, max_retries=0, timeout=30)
        summary, rows = await memory.window(self.conversation_id)
        known = await memory.retrieve(self.user.id, "", k=8)
        instructions = persona.LIVE
        if known:
            instructions += "\n\nSabes del usuario:\n" + "\n".join(f"- {m.text}" for m in known)
        if summary:
            instructions += f"\n\nResumen de la conversación hasta ahora:\n{summary}"
        history = [{"type": "message", "role": r.role, "content": [
            {"type": "input_text" if r.role == "user" else "output_text", "text": r.text[:2000]}]} for r in rows[-12:]]
        voice = (self.user.prefs or {}).get("live_voice")
        try:
            created = await self._client.live.create(
                session={"model": LIVE_MODEL, "instructions": instructions, "input": history,
                         "audio": {"output": {"voice": voice if voice in VOICES else "destello"}},
                         "delegation": {"type": "client"},
                         # El teléfono solo transporta audio: no puede alterar la sesión
                         "client": {"data_channel": {"allowed_client_events": [], "allowed_server_events": []}}},
                transport={"type": "webrtc", "sdp": sdp})
        except openai.AuthenticationError as e:
            await self._client.close()
            raise agent.AgentError("provider_auth", "OpenAI rechazó la clave API.") from e
        except openai.APIError as e:
            await self._client.close()
            log.warning("No se pudo crear la sesión de voz: %s", e)
            raise agent.AgentError("voice_unavailable", "OpenAI no pudo iniciar la voz en directo.") from e
        self._started = time.monotonic()
        self._task = agent.spawn(self._run(created.session.id))
        return created.transport.sdp

    async def _run(self, session_id: str) -> None:
        try:
            async with asyncio.timeout(get_settings().max_voice_minutes * 60):
                async with self._client.live.sideband.connect(session_id=session_id) as side:
                    self._side = side
                    await self.conn.send({"type": "voice_state", "state": "ready"})
                    async for ev in side:
                        await self._on_event(ev)
                        if ev.type == "session.closed":
                            break
        except TimeoutError:
            await self.conn.send({"type": "notice", "text": "La conversación de voz alcanzó su duración máxima."})
            await self._hang_up()
        except asyncio.CancelledError:
            raise
        except Exception:
            log.exception("La sesión de voz se cortó")
            await self.conn.send({"type": "notice", "text": "Se perdió la conexión de voz."})
        finally:
            await asyncio.shield(self._finish())

    async def _on_event(self, ev) -> None:
        if ev.type == "session.input_transcript.delta":
            await self._append("user", ev.delta)
        elif ev.type == "session.output_transcript.delta":
            await self._append("assistant", ev.delta)
        elif ev.type == "session.delegation.created":
            job = agent.spawn(self._delegate(ev.delegation.id))
            self._jobs.add(job)
            job.add_done_callback(self._jobs.discard)
        elif ev.type == "session.closed":
            self._billed = ev.usage.seconds
        elif ev.type == "error":
            log.warning("GPT-Live: %s", getattr(ev, "error", ev))

    async def _append(self, role: str, delta: str) -> None:
        if role != self._role:
            await self._flush()
            self._role = role
        self._text += delta
        if role == "user":
            self._last_user = self._text
        await self.conn.send({"type": "transcript", "role": role, "text": self._text})

    async def _flush(self) -> None:
        role, text = self._role, self._text.strip()
        self._role, self._text = "", ""
        if not text:
            return
        meta = {"voice": True}
        if role == "assistant":
            meta |= self._meta
            self._meta = {}
        (self._heard if role == "user" else self._said).append(text)
        await agent.add_message(self.user.id, self.conversation_id, role, text, meta)

    async def _delegate(self, delegation_id: str) -> None:
        await asyncio.sleep(0.35)  # la transcripción puede llegar un instante después de la petición
        async with self._work:
            task = self._last_user.strip()
            if not task:
                return

            async def emit(event: dict) -> None:
                if event["type"] == "done":
                    self._meta = {k: event[k] for k in ("sources", "actions", "provider", "model")}
                    await self.conn.send({"type": "sources", "sources": event["sources"]})
                elif event["type"] != "delta":
                    await self.conn.send(event)

            try:
                answer = await agent.respond(self.user, self.conn, self.conversation_id, task, emit, spoken=True, save=False)
            except agent.AgentError as e:
                answer = f"No se ha podido completar: {e}"
                await self.conn.send({"type": "error", "code": e.code, "message": str(e)})
            except Exception:
                log.exception("Falló una petición delegada")
                answer = "No se ha podido completar por un error interno."
            if self._side:
                for part in chunks(answer or "No hay resultado."):
                    await self._side.session.commentary.append(content=part, delegation_id=delegation_id)

    async def _hang_up(self) -> None:
        if self._client and self._side:
            try:
                await self._side.session.close()
            except Exception:
                log.info("La sesión de voz ya estaba cerrada")

    async def stop(self) -> None:
        """Cierra con elegancia y espera el consumo final; si no llega, se corta."""
        await self._hang_up()
        if self._task and not self._task.done():
            await asyncio.wait([self._task], timeout=5)
            self._task.cancel()

    async def _finish(self) -> None:
        self._side = None
        for j in list(self._jobs):
            j.cancel()
        await self._flush()
        await self._client.close()
        # Sin cierre confirmado se estima por reloj; OpenAI cobra al menos 15 s por sesión
        seconds = self._billed if self._billed is not None else time.monotonic() - self._started
        await usage.record_voice(self.user.id, max(15.0, seconds))
        await self.conn.send({"type": "voice_state", "state": "ended"})
        if self._heard:
            agent.spawn(agent.after_turn(self.user, self.conversation_id, "\n".join(self._heard)[-4000:],
                                         "\n".join(self._said)[-2000:], self.conn.send))
