"""Acciones en el teléfono. Cada una se ofrece solo si el dispositivo conectado declara que la admite."""
from .base import Context, ToolError, obj, s, tool

NOTE = (" El resultado indica lo que ocurrió de verdad: done = el sistema confirmó que se abrió; needs_user = quedó "
        "preparado y el usuario debe terminarlo; failed/unsupported/unknown = no afirmes que se hizo.")


def _supports(action: str):
    async def check(ctx: Context):
        return action in ctx.conn.capabilities
    return check


async def _act(ctx: Context, action: str, params: dict, label: str) -> dict:
    r = await ctx.conn.request("device_action", {"action": action, "params": params, "label": label}, timeout=45)
    result = {"status": str(r.get("status", "unknown")), "detail": str(r.get("detail", ""))[:300]}
    ctx.actions.append({"action": action, "label": label, **result})
    return result


def device(action: str, description: str, schema: dict, label: str):
    async def run(ctx: Context, a: dict):
        return await _act(ctx, action, a, label)
    tool(action, description + NOTE, schema, label, _supports(action))(run)


device("open_app", "Abre una aplicación instalada por su nombre (YouTube, WhatsApp, Calendario...).",
       obj(["name"], name=s("Nombre de la aplicación")), "Abriendo la aplicación")
device("youtube_search", "Abre YouTube con una búsqueda.", obj(["query"], query=s("Búsqueda")), "Abriendo YouTube")
device("spotify_search", "Abre Spotify con una búsqueda de música. Spotify no permite a otras apps iniciar la "
       "reproducción por enlace: el usuario tendrá que pulsar reproducir.",
       obj(["query"], query=s("Artista, canción o lista")), "Abriendo Spotify")
device("open_maps", "Abre el mapa: buscar un lugar o iniciar una ruta.",
       obj(["query"], query=s("Lugar o destino"), directions={"type": "boolean", "description": "Mostrar ruta"},
           mode=s("Medio", enum=["driving", "walking", "bicycling", "transit"])), "Abriendo el mapa")
device("compose_message", "Prepara un mensaje de WhatsApp, SMS o correo. NUNCA se envía solo: el usuario lo revisa y pulsa "
       "enviar. Sin número, WhatsApp deja elegir el contacto.",
       obj(["channel", "text"], channel=s("Canal", enum=["whatsapp", "sms", "email"]), text=s("Mensaje"),
           to=s("Teléfono con prefijo internacional, o correo"), subject=s("Asunto, solo correo")),
       "Preparando el mensaje")
device("set_alarm", "Crea una alarma en el reloj del teléfono.",
       obj(["hour", "minute"], hour={"type": "integer", "minimum": 0, "maximum": 23},
           minute={"type": "integer", "minimum": 0, "maximum": 59}, label=s("Nombre de la alarma")),
       "Creando la alarma")
device("set_timer", "Inicia un temporizador en el reloj del teléfono.",
       obj(["seconds"], seconds={"type": "integer", "minimum": 1, "maximum": 86400}, label=s("Nombre")),
       "Iniciando el temporizador")
device("open_camera", "Abre la cámara. La foto la toma el usuario.",
       obj(video={"type": "boolean", "description": "Modo vídeo"}), "Abriendo la cámara")
device("add_calendar_event", "Abre el formulario de evento del calendario del teléfono ya relleno, para que el usuario lo "
       "guarde. Si está disponible calendar_create, prefiere esa.",
       obj(["title", "start", "end"], title=s("Título"), start=s("Inicio local, 2026-01-31T10:00"),
           end=s("Fin local"), location=s("Lugar")), "Abriendo el calendario")
device("share_text", "Abre el menú de compartir del sistema con un texto.",
       obj(["text"], text=s("Texto")), "Abriendo compartir")


@tool("open_url", "Abre en el teléfono una página o vídeo obtenido en una búsqueda o escrito por el usuario." + NOTE,
      obj(["url"], url=s("URL exacta")), "Abriendo el enlace", _supports("open_url"))
async def open_url(ctx: Context, a: dict):
    if a["url"] not in ctx.known_urls:
        raise ToolError("Solo puedes abrir enlaces obtenidos en una búsqueda o escritos por el usuario.")
    return await _act(ctx, "open_url", {"url": a["url"]}, "Abriendo el enlace")
