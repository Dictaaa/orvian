from uuid import uuid4

from google import genai
from google.genai import errors, types

from .base import Finished, Msg, ProviderError, Request, TextDelta, ToolCall


class GeminiProvider:
    id = "gemini"

    def __init__(self, api_key: str, **client_options):
        self._client = genai.Client(api_key=api_key, **client_options)

    def _contents(self, req: Request) -> list[types.Content]:
        out = []
        for m in req.messages:
            if m.role == "tool":
                out.append(types.Content(role="user", parts=[
                    types.Part(function_response=types.FunctionResponse(
                        id=r.call_id if not r.call_id.startswith("local_") else None, name=r.name,
                        response={"error" if r.is_error else "result": r.content})) for r in m.results]))
            elif m.role == "assistant":
                parts = m.native_for(f"{self.id}:{req.model}")
                if parts is None:
                    parts = [types.Part(text=m.text)] if m.text.strip() else []
                    # Sin firma de razonamiento Gemini puede rechazar llamadas ajenas: se narran como texto
                    parts += [types.Part(text=f"[Herramienta usada: {c.name}({c.args})]") for c in m.calls]
                out.append(types.Content(role="model", parts=parts))
            else:
                out.append(types.Content(role="user", parts=[types.Part(text=m.text)]))
        return out

    async def stream(self, req: Request):
        tools = [types.Tool(function_declarations=[
            types.FunctionDeclaration(name=t.name, description=t.description, parameters_json_schema=t.schema)
            for t in req.tools])] if req.tools else None
        parts, calls, text, usage, finish = [], [], "", None, None
        try:
            chunks = await self._client.aio.models.generate_content_stream(
                model=req.model,
                contents=self._contents(req),
                config=types.GenerateContentConfig(
                    system_instruction=req.system, tools=tools, max_output_tokens=req.max_tokens,
                    thinking_config=types.ThinkingConfig(thinking_level=req.effort),
                    automatic_function_calling=types.AutomaticFunctionCallingConfig(disable=True)))
            async for chunk in chunks:
                usage = chunk.usage_metadata or usage
                if not chunk.candidates:
                    continue
                cand = chunk.candidates[0]
                finish = cand.finish_reason or finish
                for p in (cand.content.parts or []) if cand.content else []:
                    parts.append(p)
                    if p.function_call:
                        fc = p.function_call
                        calls.append(ToolCall(fc.id or f"local_{uuid4().hex}", fc.name, dict(fc.args or {})))
                    elif p.text and not p.thought:
                        text += p.text
                        yield TextDelta(p.text)
        except errors.APIError as e:
            auth = e.code in (401, 403) or "API key" in (e.message or "")
            raise ProviderError("Google rechazó la clave API." if auth
                                else f"Gemini devolvió un error ({e.code}).", auth=auth) from e
        except OSError as e:
            raise ProviderError("No se pudo conectar con Gemini.") from e

        reason = getattr(finish, "name", str(finish))
        ok = reason in ("STOP", "None")
        yield Finished(
            Msg("assistant", text, calls if ok else [], native=(f"{self.id}:{req.model}", parts)),
            input_tokens=(usage.prompt_token_count or 0) if usage else 0,
            cached_tokens=(usage.cached_content_token_count or 0) if usage else 0,
            output_tokens=((usage.candidates_token_count or 0) + (usage.thoughts_token_count or 0)) if usage else 0,
            refused=reason in ("SAFETY", "PROHIBITED_CONTENT", "BLOCKLIST"),
            truncated=reason == "MAX_TOKENS",
        )

    async def list_models(self) -> list[str]:
        try:
            pager = await self._client.aio.models.list()
            return [m.name.removeprefix("models/") async for m in pager]
        except errors.APIError as e:
            raise ProviderError("Google rechazó la clave API o no respondió.", auth=e.code in (400, 401, 403)) from e

    async def embed(self, texts):
        return None  # La memoria usa entonces búsqueda léxica (ver memory.py)

    async def close(self):
        await self._client.aio.aclose()
