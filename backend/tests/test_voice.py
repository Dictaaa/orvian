"""Voz en directo con una sesión GPT-Live simulada: orden, delegación, transcripción y consumo."""
import asyncio
from types import SimpleNamespace as NS

from sqlalchemy import select

from app import agent, voice
from app.db import Message, Session, Usage
from app.security import store_credential

from .conftest import Phone, make_conv, make_user


class FakeLive:
    def __init__(self):
        self.q, self.said, self.created = asyncio.Queue(), [], None
        outer = self

        class Side:
            async def __aenter__(self):
                return self

            async def __aexit__(self, *a):
                pass

            async def __aiter__(self):
                while True:
                    yield await outer.q.get()

        async def append(content, delegation_id):
            outer.said.append((delegation_id, content))

        async def close():
            outer.q.put_nowait(NS(type="session.closed", usage=NS(seconds=42)))

        side = Side()
        side.session = NS(commentary=NS(append=append), close=close)

        async def create(session, transport):
            outer.created = session
            return NS(session=NS(id="s1"), transport=NS(sdp="answer"))
        self.live = NS(create=create, sideband=NS(connect=lambda session_id: side))

    async def close(self):
        pass


async def test_live_call(script, monkeypatch):
    live = FakeLive()
    monkeypatch.setattr("openai.AsyncOpenAI", lambda **k: live)
    u = await make_user(primary={"provider": "anthropic", "model": "claude-opus-5-6"})
    for p in ("openai", "anthropic"):
        await store_credential(u.id, f"llm:{p}", "k" * 20)
    phone, c = Phone(u, ["open_app"], {"open_app": {"status": "done"}}), await make_conv(u)
    call = voice.VoiceCall(u, phone, c)
    assert await call.start("offer") == "answer"
    assert live.created["client"]["data_channel"]["allowed_client_events"] == []

    script.steps = [[("open_app", {"name": "Spotify"})], "Spotify está abierto."]
    for d in ("Abre ", "Spotify"):
        live.q.put_nowait(NS(type="session.input_transcript.delta", delta=d))
    live.q.put_nowait(NS(type="session.delegation.created", delegation=NS(id="d1")))
    live.q.put_nowait(NS(type="session.output_transcript.delta", delta="Un momento."))
    async with asyncio.timeout(5):
        while not live.said:
            await asyncio.sleep(0.01)
    assert live.said == [("d1", "Spotify está abierto.")]
    # Piensa el cerebro elegido, no OpenAI
    assert {n for n, _ in script.requests if n != "bg"} == {"anthropic"}
    assert "Abre Spotify" in script.requests[0][1].messages[-1].text
    await call.stop()
    while agent._background:
        await asyncio.gather(*agent._background, return_exceptions=True)
    async with Session() as db:
        rows = list(await db.scalars(select(Message).where(Message.conversation_id == c).order_by(Message.id)))
        spent = await db.scalar(select(Usage).where(Usage.user_id == u.id, Usage.purpose == "voice"))
    assert [(r.role, r.text) for r in rows] == [("user", "Abre Spotify"), ("assistant", "Un momento.")]
    assert spent.seconds == 42


def test_chunks_respect_limit_and_lose_nothing():
    text = ". ".join(["palabra " * 30] * 20) + " " + "x" * 3000
    parts = voice.chunks(text)
    assert all(len(p) <= 1300 for p in parts)
    assert "".join(parts).count("x") == 3000 and " ".join(parts).count("palabra") == 600
