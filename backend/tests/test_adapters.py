"""Los tres adaptadores con sus SDK reales contra un servidor local que habla el protocolo de cada API."""
import json
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest

from app.providers.anthropic_provider import AnthropicProvider
from app.providers.base import Finished, Msg, Request, TextDelta, ToolResult, ToolSpec
from app.providers.gemini_provider import GeminiProvider
from app.providers.openai_provider import OpenAIProvider


def anthropic_sse(second):
    start = {"type": "message_start", "message": {"id": "m", "type": "message", "role": "assistant", "model": "x",
             "content": [], "stop_reason": None, "stop_sequence": None,
             "usage": {"input_tokens": 10, "cache_read_input_tokens": 5, "output_tokens": 1}}}
    if second:
        body = [{"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}},
                {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "Hecho"}},
                {"type": "content_block_stop", "index": 0}]
    else:
        body = [{"type": "content_block_start", "index": 0,
                 "content_block": {"type": "thinking", "thinking": "", "signature": ""}},
                {"type": "content_block_delta", "index": 0, "delta": {"type": "signature_delta", "signature": "FIRMA"}},
                {"type": "content_block_stop", "index": 0},
                {"type": "content_block_start", "index": 1,
                 "content_block": {"type": "tool_use", "id": "t1", "name": "open_app", "input": {}}},
                {"type": "content_block_delta", "index": 1,
                 "delta": {"type": "input_json_delta", "partial_json": '{"name": "YouTube"}'}},
                {"type": "content_block_stop", "index": 1}]
    end = [{"type": "message_delta", "delta": {"stop_reason": "end_turn" if second else "tool_use",
                                               "stop_sequence": None}, "usage": {"output_tokens": 7}},
           {"type": "message_stop"}]
    return [(e["type"], e) for e in [start, *body, *end]]


def openai_sse(second):
    out = [{"type": "message", "id": "msg", "role": "assistant", "status": "completed",
            "content": [{"type": "output_text", "text": "Hecho", "annotations": []}]}] if second else [
        {"type": "reasoning", "id": "rs", "summary": [], "encrypted_content": "FIRMA"},
        {"type": "function_call", "id": "fc", "call_id": "t1", "name": "open_app", "arguments": '{"name": "YouTube"}',
         "status": "completed"}]
    resp = {"id": "r", "object": "response", "created_at": 1, "model": "x", "status": "completed", "output": out,
            "parallel_tool_calls": True, "tool_choice": "auto", "tools": [],
            "usage": {"input_tokens": 15, "input_tokens_details": {"cached_tokens": 5}, "output_tokens": 7,
                      "output_tokens_details": {"reasoning_tokens": 0}, "total_tokens": 22}}
    evs = [{"type": "response.output_text.delta", "delta": "Hecho", "item_id": "msg", "output_index": 0,
            "content_index": 0, "sequence_number": 1, "logprobs": []}] if second else []
    return [(e["type"], e) for e in [*evs, {"type": "response.completed", "sequence_number": 2, "response": resp}]]


def gemini_sse(second):
    part = {"text": "Hecho"} if second else {"functionCall": {"name": "open_app", "args": {"name": "YouTube"}},
                                             "thoughtSignature": "RklSTUE="}
    return [(None, {"candidates": [{"content": {"role": "model", "parts": [part]}, "finishReason": "STOP"}],
                    "usageMetadata": {"promptTokenCount": 15, "cachedContentTokenCount": 5, "candidatesTokenCount": 7}})]


@pytest.fixture
def server():
    seen = []

    class H(BaseHTTPRequestHandler):
        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            seen.append(body)
            make = anthropic_sse if "/messages" in self.path else openai_sse if "/responses" in self.path else gemini_sse
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            for name, ev in make(len(seen) > 1):
                self.wfile.write(((f"event: {name}\n" if name else "") + f"data: {json.dumps(ev)}\n\n").encode())

        def log_message(self, *a):
            pass

    s = ThreadingHTTPServer(("127.0.0.1", 0), H)
    threading.Thread(target=s.serve_forever, daemon=True).start()
    yield f"http://127.0.0.1:{s.server_port}", seen
    s.shutdown()


CASES = {
    "anthropic": (lambda u: AnthropicProvider("k", base_url=u, max_retries=0), "claude-opus-5-6"),
    "openai": (lambda u: OpenAIProvider("k", base_url=u, max_retries=0), "gpt-6.2-sol"),
    "gemini": (lambda u: GeminiProvider("k", http_options={"base_url": u}), "gemini-3.8-flash"),
}
TOOL = ToolSpec("open_app", "Abre", {"type": "object", "properties": {"name": {"type": "string"}}, "required": ["name"]})


@pytest.mark.parametrize("name", CASES)
async def test_tool_round_trip(server, name):
    url, seen = server
    make, model = CASES[name]
    p = make(url)
    msgs = [Msg("user", "abre YouTube")]
    [first] = [e async for e in p.stream(Request(model, "sys", msgs, [TOOL]))]
    assert isinstance(first, Finished)
    [call] = first.message.calls
    assert (call.name, call.args) == ("open_app", {"name": "YouTube"})
    assert (first.input_tokens, first.cached_tokens, first.output_tokens) == (15, 5, 7)

    msgs += [first.message, Msg("tool", results=[ToolResult(call.id, call.name, "done")])]
    events = [e async for e in p.stream(Request(model, "sys", msgs, [TOOL]))]
    assert [e.text for e in events if isinstance(e, TextDelta)] == ["Hecho"]
    assert events[-1].message.text == "Hecho" and not events[-1].message.calls
    # El razonamiento firmado vuelve intacto
    sent = json.dumps(seen[1])
    assert "FIRMA" in sent or "RklSTUE=" in sent

    # Otro modelo no debe recibir esa firma: se reconstruye desde lo neutral
    _ = [e async for e in p.stream(Request(model + "-otro", "sys", msgs, [TOOL]))]
    sent = json.dumps(seen[2])
    assert "FIRMA" not in sent and "RklSTUE=" not in sent
    await p.close()
