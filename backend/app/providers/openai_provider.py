import json

import openai

from .base import Finished, Msg, ProviderError, Request, TextDelta, ToolCall

EMBEDDING_MODEL = "text-embedding-3-small"


class OpenAIProvider:
    id = "openai"

    def __init__(self, api_key: str, **client_options):
        self._client = openai.AsyncOpenAI(api_key=api_key, timeout=180, **client_options)

    def _input(self, req: Request) -> list:
        out = []
        for m in req.messages:
            if m.role == "tool":
                out += [{"type": "function_call_output", "call_id": r.call_id, "output": r.content} for r in m.results]
            elif m.role == "assistant":
                items = m.native_for(f"{self.id}:{req.model}")
                if items is None:
                    items = [{"role": "assistant", "content": m.text}] if m.text.strip() else []
                    items += [{"type": "function_call", "call_id": c.id, "name": c.name,
                               "arguments": json.dumps(c.args)} for c in m.calls]
                out += items
            else:
                out.append({"role": "user", "content": m.text})
        return out

    async def stream(self, req: Request):
        final = None
        try:
            events = await self._client.responses.create(
                model=req.model,
                instructions=req.system,
                input=self._input(req),
                tools=[{"type": "function", "name": t.name, "description": t.description, "parameters": t.schema,
                        "strict": False} for t in req.tools],
                reasoning={"effort": req.effort},
                include=["reasoning.encrypted_content"],
                max_output_tokens=req.max_tokens,
                store=False,
                stream=True,
            )
            async for ev in events:
                if ev.type == "response.output_text.delta":
                    yield TextDelta(ev.delta)
                elif ev.type in ("response.completed", "response.incomplete"):
                    final = ev.response
                elif ev.type == "response.failed":
                    detail = ev.response.error.message if ev.response.error else "sin detalle"
                    raise ProviderError(f"OpenAI no pudo completar la respuesta: {detail}")
        except openai.AuthenticationError as e:
            raise ProviderError("OpenAI rechazó la clave API.", auth=True) from e
        except openai.RateLimitError as e:
            raise ProviderError("OpenAI ha alcanzado su límite o no tiene saldo.") from e
        except openai.APIStatusError as e:
            raise ProviderError(f"OpenAI devolvió un error ({e.status_code}).") from e
        except openai.APIError as e:
            raise ProviderError("No se pudo conectar con OpenAI.") from e
        if final is None:
            raise ProviderError("OpenAI cortó la respuesta antes de terminar.")

        complete = final.status == "completed"
        calls = []
        for item in final.output:
            if complete and item.type == "function_call":
                try:
                    args = json.loads(item.arguments or "{}")
                except json.JSONDecodeError:
                    args = {}
                calls.append(ToolCall(item.call_id, item.name, args))
        refused = any(p.type == "refusal" for i in final.output if i.type == "message" for p in i.content)
        u = final.usage
        yield Finished(
            Msg("assistant", final.output_text, calls,
                native=(f"{self.id}:{req.model}", [i.model_dump(exclude_none=True) for i in final.output])),
            input_tokens=u.input_tokens if u else 0,
            cached_tokens=u.input_tokens_details.cached_tokens if u and u.input_tokens_details else 0,
            output_tokens=u.output_tokens if u else 0,
            refused=refused,
            truncated=not complete,
        )

    async def list_models(self) -> list[str]:
        try:
            return [m.id async for m in self._client.models.list()]
        except openai.AuthenticationError as e:
            raise ProviderError("OpenAI rechazó la clave API.", auth=True) from e
        except openai.APIError as e:
            raise ProviderError("No se pudo consultar OpenAI.") from e

    async def embed(self, texts):
        try:
            r = await self._client.embeddings.create(model=EMBEDDING_MODEL, input=texts)
        except openai.APIError as e:
            raise ProviderError("No se pudieron calcular embeddings con OpenAI.") from e
        return EMBEDDING_MODEL, [d.embedding for d in r.data]

    async def close(self):
        await self._client.close()
