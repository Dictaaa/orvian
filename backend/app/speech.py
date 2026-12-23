"""Voz natural con Fish Audio. La app manda una frase y recibe PCM; la clave se queda en el servidor."""
import logging

import httpx

from . import usage
from .config import get_settings

log = logging.getLogger(__name__)
SAMPLE_RATE = 24000
URL = "https://api.fish.audio/v1/tts"

# Voces públicas del catálogo de Fish marcadas como licenciadas o diseñadas. Ninguna imita a una persona conocida.
VOICES = {
    "julio": ("Julio · neutro, cálido", "49143b926e1043c491cfe386758d09a0"),
    "gabriel": ("Gabriel · España, grave", "53ac6dc4ad314fed88aa28732ad9c87d"),
    "javier": ("Javier · España, cercano", "b8623413606443d5b15cdb4c35ad3c9a"),
    "rodrigo": ("Rodrigo · neutro, ágil", "ec0718028a2445fb9be8e8bfb56a0150"),
}


_client: httpx.AsyncClient | None = None


def _http() -> httpx.AsyncClient:
    """Conexión compartida: abrir una por frase añade alrededor de medio segundo a cada una."""
    global _client
    if _client is None:
        _client = httpx.AsyncClient(timeout=httpx.Timeout(30, connect=5), limits=httpx.Limits(keepalive_expiry=300))
    return _client


async def close() -> None:
    global _client
    if _client:
        await _client.aclose()
        _client = None


class SpeechError(Exception):
    pass


def voices() -> dict[str, tuple[str, str]]:
    """La primera es la predeterminada."""
    cfg = get_settings()
    return {**({"propia": (cfg.fish_voice_name, cfg.fish_voice_id)} if cfg.fish_voice_id else {}), **VOICES}


def available() -> bool:
    return bool(get_settings().fish_api_key)


async def synthesize(user_id: str, text: str, voice: str) -> bytes:
    cfg = get_settings()
    free = cfg.fish_model.endswith("-free")
    if not free and await usage.over_budget(user_id):
        raise SpeechError("Has alcanzado el límite de gasto de hoy.")
    try:
        r = await _http().post(URL, headers={"Authorization": f"Bearer {cfg.fish_api_key}", "model": cfg.fish_model}, json={
            "text": text, "reference_id": voices()[voice][1], "format": "pcm", "sample_rate": SAMPLE_RATE, "latency": "balanced"})
    except httpx.HTTPError as e:
        raise SpeechError("Fish Audio no responde.") from e
    if r.status_code != 200:
        log.warning("Fish Audio respondió %s: %s", r.status_code, r.text[:200])
        if r.headers.get("x-fish-error-code") == "api_key_spend_limit_exceeded":
            raise SpeechError("La clave de Fish Audio ha llegado a su tope de gasto.")
        raise SpeechError({401: "La clave de Fish Audio no es válida.", 402: "Fish Audio se quedó sin saldo.",
                           429: "Fish Audio ha alcanzado su límite de uso."}.get(r.status_code, "Fish Audio ha fallado."))
    if not free:
        await usage.record_speech(user_id, cfg.fish_model, len(text.encode()))
    return r.content
