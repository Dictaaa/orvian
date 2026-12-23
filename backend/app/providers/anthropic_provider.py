import anthropic

from .base import Finished, Msg, ProviderError, Request, TextDelta, ToolCall


class AnthropicProvider:
    id = "anthropic"

    def __init__(self, api_key: str, **client_options):
        self._client = anthropic.AsyncAnthropic(api_key=api_key, timeout=180, **client_options)

    def _messages(self, req: Request) -> list[dict]:
        out = []
        for m in req.messages:
            if m.role == "tool":
                out.append({"role": "user", "content": [
                    {"type": "tool_result", "tool_use_id": r.call_id, "content": r.content, "is_error": r.is_error}
                    for r in m.results]})
            elif m.role == "assistant":
                content = m.native_for(f"{self.id}:{req.model}")
                if content is None:
                    content = [{"type": "text", "text": m.text}] if m.text.strip() else []
                    content += [{"type": "tool_use", "id": c.id, "name": c.name, "input": c.args} for c in m.calls]
                out.append({"role": "assistant", "content": content})
            else:
                out.append({"role": "user", "content": m.text})
        return out

    async def stream(self, req: Request):
        extra = {}
        # Haiku no admite respaldo en servidor ante un rechazo de seguridad; Opus y Sonnet sí
        if "haiku" not in req.model:
            extra = {"betas": ["server-side-fallback-2026-07-01"], "fallbacks": "default"}
        try:
            async with self._client.beta.messages.stream(
                model=req.model,
                max_tokens=req.max_tokens,
                system=[{"type": "text", "text": req.system, "cache_control": {"type": "ephemeral"}}],
                cache_control={"type": "ephemeral"},
                messages=self._messages(req),
                tools=[{"name": t.name, "description": t.description, "input_schema": t.schema} for t in req.tools],
                output_config={"effort": req.effort},
                **extra,
            ) as stream:
                async for text in stream.text_stream:
                    yield TextDelta(text)
                final = await stream.get_final_message()
        except anthropic.AuthenticationError as e:
            raise ProviderError("Anthropic rechazó la clave API.", auth=True) from e
        except anthropic.RateLimitError as e:
            raise ProviderError("Anthropic ha alcanzado su límite de peticiones.") from e
        except anthropic.APIStatusError as e:
            raise ProviderError(f"Anthropic devolvió un error ({e.status_code}): {e.message}") from e
        except anthropic.APIConnectionError as e:
            raise ProviderError("No se pudo conectar con Anthropic.") from e

        # Solo se ejecutan herramientas si el modelo terminó la petición de forma limpia
        calls = [ToolCall(b.id, b.name, b.input) for b in final.content if b.type == "tool_use"] \
            if final.stop_reason == "tool_use" else []
        u = final.usage
        cached = u.cache_read_input_tokens or 0
        yield Finished(
            Msg("assistant", "".join(b.text for b in final.content if b.type == "text"), calls,
                native=(f"{self.id}:{req.model}", final.content)),
            input_tokens=u.input_tokens + (u.cache_creation_input_tokens or 0) + cached,
            cached_tokens=cached,
            output_tokens=u.output_tokens,
            refused=final.stop_reason == "refusal",
            truncated=final.stop_reason in ("max_tokens", "schema_enforcement_failed"),
        )

    async def list_models(self) -> list[str]:
        try:
            return [m.id async for m in self._client.models.list()]
        except anthropic.AuthenticationError as e:
            raise ProviderError("Anthropic rechazó la clave API.", auth=True) from e
        except anthropic.APIError as e:
            raise ProviderError("No se pudo consultar Anthropic.") from e

    async def embed(self, texts):
        return None

    async def close(self):
        await self._client.close()
