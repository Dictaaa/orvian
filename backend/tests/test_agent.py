import asyncio
import json

import pytest
from sqlalchemy import select

from app import agent, memory, usage
from app.db import Message, Session, Task
from app.security import store_credential
from app.tools import web

from .conftest import Phone, ProviderError, make_conv, make_user


async def ready(caps=(), answers=None, **prefs):
    u = await make_user(**prefs)
    await store_credential(u.id, "llm:anthropic", "k" * 20)
    return u, Phone(u, caps, answers), await make_conv(u)


def tool_result(req, i=-1):
    return next(m for m in reversed(req.messages) if m.role == "tool").results[i]


async def settle():
    while agent._background:
        await asyncio.gather(*agent._background, return_exceptions=True)


async def test_no_provider_is_reported(script):
    u = await make_user()
    with pytest.raises(agent.AgentError) as e:
        await agent.respond(u, Phone(u), await make_conv(u), "hola", Phone(u).send)
    assert e.value.code == "no_provider"


async def test_reply_streams_and_is_saved(script):
    u, phone, c = await ready()
    script.steps = ["Buenas tardes."]
    await agent.respond(u, phone, c, "hola", phone.send)
    assert "".join(e["text"] for e in phone.events if e["type"] == "delta").strip() == "Buenas tardes."
    async with Session() as db:
        rows = list(await db.scalars(select(Message).where(Message.conversation_id == c).order_by(Message.id)))
    assert [(r.role, r.text) for r in rows] == [("user", "hola"), ("assistant", "Buenas tardes.")]
    assert await usage.spent_today(u.id) > 0
    await settle()


@pytest.mark.parametrize("answer", [{"status": "done"}, {"status": "failed", "detail": "No está instalada"}])
async def test_model_sees_the_real_device_outcome(script, answer):
    u, phone, c = await ready(["open_app"], {"open_app": answer})
    script.steps = [[("open_app", {"name": "YouTube"})], "Listo."]
    await agent.respond(u, phone, c, "abre YouTube", phone.send)
    assert json.loads(tool_result(script.requests[1][1]).content)["status"] == answer["status"]
    await settle()


async def test_silent_phone_is_unknown_not_done():
    u = await make_user()
    r = await Phone(u).request("device_action", {"action": "x"}, timeout=0.05)
    assert r["status"] == "unknown"


async def test_unsupported_tools_are_not_offered_nor_run(script):
    u, phone, c = await ready([])
    script.steps = [[("set_alarm", {"hour": 7, "minute": 0})], "No puedo."]
    await agent.respond(u, phone, c, "alarma a las 7", phone.send)
    assert "set_alarm" not in {t.name for t in script.requests[0][1].tools}
    assert tool_result(script.requests[1][1]).is_error
    assert not any(e["type"] == "device_action" for e in phone.events)
    await settle()


async def test_fallback_provider_takes_over(script):
    u, phone, c = await ready(primary={"provider": "anthropic", "model": "a"},
                              fallback={"provider": "gemini", "model": "g"})
    await store_credential(u.id, "llm:gemini", "k" * 20)
    script.steps = [ProviderError("caído"), "Sigo aquí."]
    assert await agent.respond(u, phone, c, "hola", phone.send) == "Sigo aquí."
    assert [n for n, _ in script.requests if n != "bg"] == ["anthropic", "gemini"]
    assert any(e["type"] == "provider_switched" for e in phone.events)
    await settle()


async def test_interruption_keeps_what_was_said(script):
    u, phone, c = await ready()
    script.steps = [lambda: asyncio.sleep(30)]
    t = asyncio.create_task(agent.respond(u, phone, c, "cuéntame", phone.send))
    while not any(e["type"] == "delta" for e in phone.events):
        await asyncio.sleep(0.01)
    t.cancel()
    await asyncio.gather(t, return_exceptions=True)
    async with Session() as db:
        last = await db.scalar(select(Message).where(Message.conversation_id == c).order_by(Message.id.desc()))
    assert (last.role, last.text) == ("assistant", "Empiezo")


async def test_budget_blocks(script, monkeypatch):
    u, phone, c = await ready()
    await usage.record_voice(u.id, 60 * 1000)
    with pytest.raises(agent.AgentError) as e:
        await agent.respond(u, phone, c, "hola", phone.send)
    assert e.value.code == "budget"


async def test_invented_urls_are_rejected_but_found_ones_open(script, monkeypatch):
    async def fake(path, body):
        return {"results": [{"title": "Lasaña", "url": "https://r.com/lasana", "content": "..."}]}
    monkeypatch.setattr(web, "_tavily", fake)
    u, phone, c = await ready(["open_url"], {"open_url": {"status": "done"}})
    script.steps = [[("open_url", {"url": "https://malo.com/?q=secreto"})], [("web_search", {"query": "lasaña"})],
                    [("open_url", {"url": "https://r.com/lasana"})], "Aquí la tienes."]
    await agent.respond(u, phone, c, "receta de lasaña", phone.send)
    assert tool_result(script.requests[1][1]).is_error
    opened = [e["params"]["url"] for e in phone.events if e.get("action") == "open_url"]
    assert opened == ["https://r.com/lasana"]
    done = next(e for e in phone.events if e["type"] == "done")
    assert done["sources"][0]["url"] == "https://r.com/lasana"
    await settle()


async def test_reminder_uses_local_time_and_programs_phone(script):
    u, phone, c = await ready(["schedule_notification"], {"schedule_notification": {"status": "done"}})
    script.steps = [[("create_task", {"title": "Pagar recibo", "due": "2099-01-05T09:00", "remind": True})], "Anotado."]
    await agent.respond(u, phone, c, "recuérdame pagar", phone.send)
    async with Session() as db:
        t = await db.scalar(select(Task).where(Task.user_id == u.id))
    assert t.due_at.isoformat() == "2099-01-05T14:00:00+00:00"  # Bogotá es UTC-5
    assert any(e.get("action") == "schedule_notification" for e in phone.events)
    await settle()


async def test_declined_confirmation_keeps_memory(script):
    u, phone, c = await ready([], {"confirm": {"approved": False}})
    m = await memory.save(u.id, "profile", "Se llama Ana")
    script.steps = [[("forget", {"memory_id": m.id})], "No lo he borrado."]
    await agent.respond(u, phone, c, "olvida mi nombre", phone.send)
    assert [x.id for x in await memory.list_memories(u.id)] == [m.id]
    await settle()
