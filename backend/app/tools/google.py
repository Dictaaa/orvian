"""Google Calendar y Gmail con OAuth oficial. Gmail: leer y crear borradores; nunca envía."""
import base64
import hashlib
import json
import secrets
import time
from email.message import EmailMessage
from urllib.parse import quote, urlencode

import httpx
from cryptography.fernet import InvalidToken

from ..config import get_settings
from ..security import _fernet, delete_credential, load_credential, store_credential
from .base import Context, ToolError, obj, s, tool
from .personal import parse_local, zone

SCOPES = ["https://www.googleapis.com/auth/calendar.events", "https://www.googleapis.com/auth/gmail.readonly",
          "https://www.googleapis.com/auth/gmail.compose"]
KIND = "google"
CAL = "https://www.googleapis.com/calendar/v3/calendars/primary/events"
GMAIL = "https://gmail.googleapis.com/gmail/v1/users/me"
_access: dict[str, tuple[str, float]] = {}


def configured() -> bool:
    return bool(get_settings().google_client_id and get_settings().google_client_secret)


def redirect_uri() -> str:
    return get_settings().public_url.rstrip("/") + "/v1/google/callback"


def seal(data: dict) -> str:
    return _fernet().encrypt(json.dumps(data).encode()).decode()


def unseal(token: str, ttl: int) -> dict | None:
    try:
        return json.loads(_fernet().decrypt(token.encode(), ttl=ttl))
    except InvalidToken:
        return None


def auth_url(user_id: str) -> str:
    verifier = secrets.token_urlsafe(64)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    return "https://accounts.google.com/o/oauth2/v2/auth?" + urlencode({
        "client_id": get_settings().google_client_id, "redirect_uri": redirect_uri(), "response_type": "code",
        "scope": " ".join(SCOPES), "access_type": "offline", "prompt": "consent", "code_challenge": challenge,
        "code_challenge_method": "S256", "state": seal({"use": "state", "uid": user_id, "v": verifier})})


def ticket(state: str, code: str) -> str | None:
    """El navegador no demuestra quién es: se devuelve un tique que solo sirve en la app del mismo usuario."""
    st = unseal(state, 600)
    return seal({"use": "ticket", "uid": st["uid"], "v": st["v"], "code": code}) \
        if st and st.get("use") == "state" else None


async def _token(data: dict) -> dict:
    cfg = get_settings()
    async with httpx.AsyncClient(timeout=20) as c:
        r = await c.post("https://oauth2.googleapis.com/token", data={
            "client_id": cfg.google_client_id, "client_secret": cfg.google_client_secret, **data})
    if r.status_code != 200:
        raise ToolError("Google rechazó la autorización. Hay que volver a conectar la cuenta en Configuración.")
    return r.json()


async def complete(user_id: str, sealed: str) -> None:
    t = unseal(sealed, 300)
    if not t or t.get("use") != "ticket" or t["uid"] != user_id:
        raise ToolError("Este enlace de conexión no es válido para tu cuenta.")
    r = await _token({"grant_type": "authorization_code", "code": t["code"], "code_verifier": t["v"],
                      "redirect_uri": redirect_uri()})
    if "refresh_token" not in r:
        raise ToolError("Google no concedió acceso permanente. Inténtalo de nuevo.")
    await store_credential(user_id, KIND, r["refresh_token"], hint=r.get("scope", "")[:120])
    _access.pop(user_id, None)


async def disconnect(user_id: str) -> None:
    refresh = await load_credential(user_id, KIND)
    await delete_credential(user_id, KIND)
    _access.pop(user_id, None)
    if refresh:
        async with httpx.AsyncClient(timeout=20) as c:
            try:
                await c.post("https://oauth2.googleapis.com/revoke", data={"token": refresh})
            except httpx.HTTPError:
                pass  # la copia local ya se borró


async def _call(ctx: Context, method: str, url: str, **kw) -> dict:
    uid = ctx.user.id
    token, exp = _access.get(uid, ("", 0))
    if exp < time.time() + 60:
        r = await _token({"grant_type": "refresh_token", "refresh_token": await load_credential(uid, KIND)})
        token = r["access_token"]
        _access[uid] = (token, time.time() + r["expires_in"])
    async with httpx.AsyncClient(timeout=30) as c:
        try:
            r = await c.request(method, url, headers={"Authorization": f"Bearer {token}"}, **kw)
        except httpx.HTTPError as e:
            raise ToolError("No se pudo conectar con Google.") from e
    if r.status_code == 403:
        raise ToolError("Falta conceder ese permiso en tu cuenta de Google.")
    if r.status_code >= 400:
        raise ToolError(f"Google devolvió un error ({r.status_code}).")
    return r.json() if r.content else {}


async def _connected(ctx: Context):
    return configured() and await load_credential(ctx.user.id, KIND) is not None


def _event(e: dict) -> dict:
    return {"id": e["id"], "title": e.get("summary", "(sin título)"), "location": e.get("location"),
            "start": e["start"].get("dateTime") or e["start"].get("date"),
            "end": e["end"].get("dateTime") or e["end"].get("date"),
            "attendees": [x.get("email") for x in e.get("attendees", [])]}


async def _events(ctx: Context, start, end) -> list[dict]:
    r = await _call(ctx, "GET", CAL, params={"timeMin": start.isoformat(), "timeMax": end.isoformat(),
                                             "singleEvents": "true", "orderBy": "startTime", "maxResults": 100})
    return [_event(e) for e in r.get("items", []) if e.get("status") != "cancelled"]


@tool("calendar_list", "Consulta Google Calendar entre dos momentos.",
      obj(["start", "end"], start=s("Inicio local, 2026-01-31T00:00"), end=s("Fin local")),
      "Consultando tu calendario", _connected)
async def calendar_list(ctx: Context, a: dict):
    return await _events(ctx, parse_local(ctx, a["start"]), parse_local(ctx, a["end"])) or "No hay eventos."


@tool("calendar_create", "Crea un evento en Google Calendar. Comprueba conflictos y pide confirmación al usuario por su "
      "cuenta. No invites a nadie que el usuario no haya mencionado.",
      obj(["title", "start", "end"], title=s("Título"), start=s("Inicio local, 2026-01-31T10:00"), end=s("Fin local"),
          location=s("Lugar"), description=s("Notas"),
          attendees={"type": "array", "items": {"type": "string"}, "description": "Correos de invitados"}),
      "Preparando el evento", _connected)
async def calendar_create(ctx: Context, a: dict):
    start, end = parse_local(ctx, a["start"]), parse_local(ctx, a["end"])
    if end <= start:
        raise ToolError("El evento debe terminar después de empezar.")
    clash = [e for e in await _events(ctx, start, end) if "T" in e["start"]]
    details = [a["title"], f"{start:%d/%m/%Y %H:%M} – {end:%H:%M}"]
    if a.get("location"):
        details.append(a["location"])
    if a.get("attendees"):
        details.append("Se enviará invitación a: " + ", ".join(a["attendees"]))
    details += [f"Coincide con «{e['title']}»" for e in clash]
    if not await ctx.confirm("Crear evento", details):
        return {"created": False, "reason": "El usuario no lo confirmó", "conflicts": clash}
    e = await _call(ctx, "POST", CAL, params={"sendUpdates": "all" if a.get("attendees") else "none"}, json={
        "summary": a["title"], "location": a.get("location"), "description": a.get("description"),
        "start": {"dateTime": start.isoformat(), "timeZone": str(zone(ctx))},
        "end": {"dateTime": end.isoformat(), "timeZone": str(zone(ctx))},
        "attendees": [{"email": m} for m in a.get("attendees", [])]})
    return {"created": True, "event": _event(e), "conflicts": clash}


@tool("calendar_update", "Mueve o cambia un evento existente. Pide confirmación al usuario por su cuenta.",
      obj(["event_id"], event_id=s("id de calendar_list"), title=s("Nuevo título"), start=s("Nuevo inicio local"),
          end=s("Nuevo fin local"), location=s("Nuevo lugar")), "Preparando el cambio", _connected)
async def calendar_update(ctx: Context, a: dict):
    url = f"{CAL}/{quote(a['event_id'], safe='')}"
    old = _event(await _call(ctx, "GET", url))
    if bool(a.get("start")) != bool(a.get("end")):
        raise ToolError("Para mover un evento indica inicio y fin.")
    patch, details = {}, [f"Evento: {old['title']} ({old['start']})"]
    for key, field, name in (("title", "summary", "Título"), ("location", "location", "Lugar")):
        if a.get(key):
            patch[field] = a[key]
            details.append(f"{name}: {a[key]}")
    if a.get("start"):
        start, end = parse_local(ctx, a["start"]), parse_local(ctx, a["end"])
        patch["start"] = {"dateTime": start.isoformat(), "timeZone": str(zone(ctx))}
        patch["end"] = {"dateTime": end.isoformat(), "timeZone": str(zone(ctx))}
        details.append(f"Nuevo horario: {start:%d/%m/%Y %H:%M} – {end:%H:%M}")
    if not patch:
        raise ToolError("No se indicó ningún cambio.")
    if not await ctx.confirm("Modificar evento", details):
        return "El usuario no lo confirmó. No se ha cambiado nada."
    return {"updated": True, "event": _event(await _call(ctx, "PATCH", url, json=patch))}


@tool("calendar_delete", "Elimina un evento. Pide confirmación al usuario por su cuenta.",
      obj(["event_id"], event_id=s("id de calendar_list")), "Preparando la eliminación", _connected)
async def calendar_delete(ctx: Context, a: dict):
    url = f"{CAL}/{quote(a['event_id'], safe='')}"
    e = _event(await _call(ctx, "GET", url))
    if not await ctx.confirm("Eliminar evento", [e["title"], str(e["start"])]):
        return "El usuario no lo confirmó. El evento sigue en el calendario."
    await _call(ctx, "DELETE", url)
    return {"deleted": True}


def _body(part: dict) -> str:
    if part.get("mimeType") == "text/plain" and part.get("body", {}).get("data"):
        raw = part["body"]["data"]
        return base64.urlsafe_b64decode(raw + "=" * (-len(raw) % 4)).decode("utf-8", "replace")
    return "".join(_body(p) for p in part.get("parts", []))


@tool("gmail_search", "Busca correos con la sintaxis de Gmail (from:, is:unread, newer_than:7d...).",
      obj(["query"], query=s("Búsqueda")), "Revisando tu correo", _connected)
async def gmail_search(ctx: Context, a: dict):
    ids = (await _call(ctx, "GET", f"{GMAIL}/messages", params={"q": a["query"], "maxResults": 10})).get("messages", [])
    out = []
    for i in ids:
        m = await _call(ctx, "GET", f"{GMAIL}/messages/{i['id']}",
                        params={"format": "metadata", "metadataHeaders": ["From", "Subject", "Date"]})
        h = {x["name"]: x["value"] for x in m["payload"].get("headers", [])}
        out.append({"id": i["id"], "from": h.get("From"), "subject": h.get("Subject"), "date": h.get("Date"),
                    "snippet": m.get("snippet")})
    return out or "Sin correos."


@tool("gmail_read", "Lee un correo completo.", obj(["message_id"], message_id=s("id de gmail_search")),
      "Leyendo el correo", _connected)
async def gmail_read(ctx: Context, a: dict):
    m = await _call(ctx, "GET", f"{GMAIL}/messages/{quote(a['message_id'], safe='')}", params={"format": "full"})
    return {"text": _body(m["payload"])[:15000] or m.get("snippet", "")}


@tool("gmail_draft", "Crea un borrador en Gmail. No lo envía: el usuario lo revisa y lo envía desde Gmail.",
      obj(["to", "subject", "body"], to=s("Destinatario"), subject=s("Asunto"), body=s("Texto")),
      "Redactando el borrador", _connected)
async def gmail_draft(ctx: Context, a: dict):
    if not await ctx.confirm("Guardar borrador en Gmail", [f"Para: {a['to']}", a["subject"], a["body"][:500]]):
        return "El usuario no lo confirmó."
    msg = EmailMessage()
    msg["To"], msg["Subject"] = a["to"], a["subject"]
    msg.set_content(a["body"])
    await _call(ctx, "POST", f"{GMAIL}/drafts",
                json={"message": {"raw": base64.urlsafe_b64encode(msg.as_bytes()).decode()}})
    return {"draft_created": True, "sent": False}
