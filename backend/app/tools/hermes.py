"""Hermes Agent como ejecutor opcional de trabajos largos (API de Runs).

Su API da acceso a terminal y ficheros del servidor donde corre, y aísla usuarios creando un perfil por
cada uno. Por eso solo se ofrece a las cuentas de ORVIAN_HERMES_ALLOWED_EMAILS y siempre con confirmación."""
import asyncio
import time

import httpx

from ..config import get_settings
from .base import Context, ToolError, obj, s, tool

DONE = {"completed", "failed", "cancelled", "interrupted"}


async def _allowed(ctx: Context):
    cfg = get_settings()
    emails = {e.strip().lower() for e in cfg.hermes_allowed_emails.split(",") if e.strip()}
    return bool(cfg.hermes_url and cfg.hermes_api_key) and ctx.user.email in emails


@tool("hermes_task", "Encarga a Hermes Agent un trabajo largo que necesite ordenador: programar, procesar archivos, "
      "automatizaciones de servidor. No la uses para preguntas, búsquedas ni acciones del teléfono. Hermes no ve esta "
      "conversación: describe el encargo completo.",
      obj(["instructions"], instructions=s("Encargo completo y autónomo")), "Hermes está trabajando", _allowed)
async def hermes_task(ctx: Context, a: dict):
    if not await ctx.confirm("Encargar a Hermes", [a["instructions"][:600],
                                                   "Hermes puede ejecutar comandos en su servidor."]):
        return "El usuario no lo confirmó."
    cfg = get_settings()
    async with httpx.AsyncClient(base_url=cfg.hermes_url.rstrip("/"), timeout=30, headers={
            "Authorization": f"Bearer {cfg.hermes_api_key}", "X-Hermes-Session-Key": ctx.user.id}) as c:
        try:
            r = await c.post("/v1/runs", json={"input": a["instructions"]})
            r.raise_for_status()
            run = r.json()["run_id"]
            deadline = time.monotonic() + 600
            while time.monotonic() < deadline:
                await asyncio.sleep(2)
                st = (await c.get(f"/v1/runs/{run}")).raise_for_status().json()
                if st.get("status") in DONE:
                    return {"status": st["status"], "output": str(st.get("output") or "")[:15000]}
                if st.get("pending_controls"):
                    await c.post(f"/v1/runs/{run}/cancel")
                    return {"status": "cancelled", "output": "Hermes pidió una aprobación o aclaración que esta app aún no "
                                                             "puede responder. El encargo se canceló."}
            await c.post(f"/v1/runs/{run}/cancel")
            return {"status": "cancelled", "output": "Superó los 10 minutos y se pidió cancelarlo."}
        except httpx.HTTPError as e:
            raise ToolError("Hermes no está disponible.") from e
