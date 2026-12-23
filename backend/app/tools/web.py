"""Búsqueda y lectura web (Tavily) y vídeos (YouTube Data API, o Tavily limitado a youtube.com)."""
import httpx

from ..config import get_settings
from .base import Context, ToolError, obj, s, tool


async def _has_tavily(_):
    return bool(get_settings().tavily_api_key)


async def _has_video(_):
    return bool(get_settings().youtube_api_key or get_settings().tavily_api_key)


async def _tavily(path: str, body: dict) -> dict:
    async with httpx.AsyncClient(timeout=30) as c:
        try:
            r = await c.post(f"https://api.tavily.com/{path}", json=body,
                             headers={"Authorization": f"Bearer {get_settings().tavily_api_key}"})
            r.raise_for_status()
        except httpx.HTTPStatusError as e:
            raise ToolError({401: "La clave de Tavily no es válida.", 429: "Límite de búsquedas alcanzado.",
                             432: "Se agotaron los créditos de búsqueda."}.get(
                e.response.status_code, "El buscador devolvió un error.")) from e
        except httpx.HTTPError as e:
            raise ToolError("No se pudo conectar con el buscador.") from e
        return r.json()


@tool("web_search", "Busca información actual en Internet: noticias, precios, productos, recetas, documentación. Para "
      "comparar o recomendar, haz varias búsquedas distintas y lee las mejores páginas con read_page.",
      obj(["query"], query=s("Consulta concreta"), topic=s("Tipo", enum=["general", "news", "finance"]),
          recent=s("Limitar por antigüedad", enum=["day", "week", "month", "year"])),
      "Buscando en Internet", _has_tavily)
async def web_search(ctx: Context, a: dict):
    body = {"query": a["query"], "topic": a.get("topic", "general"), "max_results": 6, "search_depth": "basic",
            "include_published_date": True}
    if a.get("recent"):
        body["time_range"] = a["recent"]
    out = []
    for r in (await _tavily("search", body)).get("results", []):
        ctx.add_source(r["title"], r["url"])
        out.append({"title": r["title"], "url": r["url"], "published": r.get("published_date"),
                    "content": r["content"][:1500]})
    return out or "Sin resultados."


@tool("read_page", "Lee el texto completo de una página devuelta por una búsqueda o escrita por el usuario.",
      obj(["url"], url=s("URL exacta")), "Leyendo la página", _has_tavily)
async def read_page(ctx: Context, a: dict):
    if a["url"] not in ctx.known_urls:
        raise ToolError("Solo puedes leer páginas obtenidas en una búsqueda o escritas por el usuario.")
    results = (await _tavily("extract", {"urls": [a["url"]]})).get("results", [])
    if not results:
        raise ToolError("Esa página no se deja leer.")
    return {"url": a["url"], "text": (results[0].get("raw_content") or "")[:20000]}


@tool("video_search", "Busca vídeos de YouTube. Devuelve enlaces reales; para reproducir uno usa open_url con su URL.",
      obj(["query"], query=s("Qué vídeo se busca")), "Buscando vídeos", _has_video)
async def video_search(ctx: Context, a: dict):
    key = get_settings().youtube_api_key
    out = []
    if key:
        async with httpx.AsyncClient(timeout=20) as c:
            try:
                r = await c.get("https://www.googleapis.com/youtube/v3/search", headers={"X-Goog-Api-Key": key},
                                params={"part": "snippet", "type": "video", "maxResults": 5, "q": a["query"],
                                        "safeSearch": "moderate"})
                r.raise_for_status()
            except httpx.HTTPError as e:
                raise ToolError("YouTube no respondió a la búsqueda (clave o cuota).") from e
        for i in r.json().get("items", []):
            sn = i["snippet"]
            out.append({"title": sn["title"], "channel": sn["channelTitle"],
                        "url": f"https://www.youtube.com/watch?v={i['id']['videoId']}"})
    else:
        data = await _tavily("search", {"query": a["query"], "max_results": 5, "include_domains": ["youtube.com"]})
        out = [{"title": r["title"], "url": r["url"]} for r in data.get("results", []) if "watch?v=" in r["url"]]
    for v in out:
        ctx.add_source(v["title"], v["url"], "video")
    return out or "Sin vídeos."
