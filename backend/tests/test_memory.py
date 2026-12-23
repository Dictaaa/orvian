import json

from app import agent, memory
from app.security import store_credential

from .conftest import make_conv, make_user


async def user():
    u = await make_user()
    await store_credential(u.id, "llm:anthropic", "k" * 20)
    return u


async def test_retrieval_is_relevant_and_isolated():
    a, b = await user(), await user()
    await memory.save(a.id, "project", "Su proyecto Faro es una tienda de lámparas")
    await memory.save(a.id, "preference", "Le gusta el café sin azúcar")
    await memory.save(b.id, "project", "Su proyecto Faro es secreto")
    got = await memory.retrieve(a.id, "¿cómo va el proyecto Faro?")
    assert [m.text for m in got] == ["Su proyecto Faro es una tienda de lámparas"]


async def test_semantic_match_without_shared_words(monkeypatch):
    u = await user()

    async def fake(_, texts):
        return "m", [[1.0, 0.0] if any(w in t for w in ("perro", "mascota")) else [0.0, 1.0] for t in texts]
    monkeypatch.setattr(memory, "_embed", fake)
    await memory.save(u.id, "fact", "Tiene un perro llamado Toby")
    await memory.save(u.id, "fact", "Trabaja en Medellín")
    assert [m.text for m in await memory.retrieve(u.id, "mascota")] == ["Tiene un perro llamado Toby"]


async def test_learning_updates_instead_of_duplicating(script):
    u = await user()
    c = await make_conv(u)
    old = await memory.save(u.id, "profile", "Vive en Bogotá")
    script.background = "```json\n" + json.dumps({"operations": [
        {"op": "update", "n": 1, "kind": "profile", "text": "Vive en Medellín", "importance": 0.9},
        {"op": "update", "n": 99, "text": "inventado"}, {"op": "delete", "n": "x"}, "basura"]}) + "\n```"
    await memory.learn(u, c, "me mudé a Medellín", "Enhorabuena por el cambio")
    [m] = await memory.list_memories(u.id)
    assert m.text == "Vive en Medellín"
    # Olvidar borra también la versión antigua
    await memory.forget(u.id, m.id)
    async with memory.Session() as db:
        assert await db.get(memory.Memory, old.id) is None


async def test_memory_can_be_turned_off(script):
    u = await make_user(memory_enabled=False)
    await store_credential(u.id, "llm:anthropic", "k" * 20)
    assert await memory.learn(u, "c", "me llamo Ana y vivo lejos", "Encantado") == []
    assert script.requests == []


async def test_finds_past_conversation():
    u, other = await user(), await user()
    c, now = await make_conv(u), await make_conv(u)
    await agent.add_message(u.id, c, "user", "Quiero lanzar mi proyecto de huertos urbanos en marzo")
    await agent.add_message(u.id, c, "assistant", "Marzo es pronto: falta el permiso municipal.")
    await agent.add_message(other.id, await make_conv(other), "user", "huertos ajenos")
    [hit] = await memory.search_history(u.id, "proyecto huertos", exclude=now)
    assert "permiso municipal" in hit["excerpt"][1]["text"]


async def test_long_conversation_is_summarised(script):
    u = await user()
    c = await make_conv(u)
    for i in range(memory.WINDOW_MAX + 2):
        await agent.add_message(u.id, c, "user" if i % 2 == 0 else "assistant", f"mensaje {i}")
    script.background = "Resumen fiel."
    await memory.compact(u, c)
    summary, rows = await memory.window(c)
    assert summary == "Resumen fiel." and len(rows) == memory.WINDOW_KEEP
