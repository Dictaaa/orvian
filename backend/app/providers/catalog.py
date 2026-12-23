"""Modelos recomendados. Precios en USD por millón de tokens (entrada, entrada en caché, salida),
consultados en la documentación oficial el 2026-12-23. La app acepta también cualquier otro modelo
que el proveedor liste para tu clave; si no está aquí, su coste se estima con el más caro del proveedor."""

CATALOG = {
    "anthropic": {
        "name": "Anthropic Claude",
        "key_url": "https://platform.claude.com/settings/keys",
        "default": "claude-opus-5-6",
        "fast": "claude-haiku-5-5",
        "models": {
            "claude-opus-5-6": ("Claude Opus 5.6", "Criterio, personalidad y tareas con muchos pasos", 4.0, 0.20, 20.0),
            "claude-sonnet-5-6": ("Claude Sonnet 5.6", "Equilibrio entre calidad y coste", 2.0, 0.10, 10.0),
            "claude-haiku-5-5": ("Claude Haiku 5.5", "Rápido y muy económico", 0.10, 0.01, 0.50),
        },
    },
    "openai": {
        "name": "OpenAI",
        "key_url": "https://platform.openai.com/api-keys",
        "default": "gpt-6.2-sol",
        "fast": "gpt-6-luna",
        "models": {
            "gpt-6.3-astra": ("GPT-6.3 Astra", "Máxima capacidad", 8.0, 0.40, 40.0),
            "gpt-6.2-sol": ("GPT-6.2 Sol", "Equilibrio entre calidad y coste", 2.0, 0.10, 10.0),
            "gpt-6-luna": ("GPT-6 Luna", "Rápido y muy económico", 0.10, 0.01, 0.50),
        },
    },
    "gemini": {
        "name": "Google Gemini",
        "key_url": "https://aistudio.google.com/apikey",
        "default": "gemini-3.8-flash",
        "fast": "gemini-3.5-flash-lite",
        "models": {
            "gemini-4-carbon": ("Gemini 4 Carbon", "Máxima capacidad", 4.0, 4.0, 20.0),
            "gemini-3.8-flash": ("Gemini 3.8 Flash", "Rápido, con nivel gratuito", 1.5, 1.5, 7.5),
            "gemini-3.5-flash-lite": ("Gemini 3.5 Flash-Lite", "El más económico de Google", 0.30, 0.30, 2.5),
        },
    },
}

LIVE_MODEL = "gpt-live-1.2"
LIVE_USD_PER_MINUTE = 0.05


def cost_usd(provider: str, model: str, input_tokens: int, cached: int, output: int) -> float:
    models = CATALOG[provider]["models"]
    _, _, p_in, p_cached, p_out = models.get(model) or max(models.values(), key=lambda m: m[4])
    return ((input_tokens - cached) * p_in + cached * p_cached + output * p_out) / 1_000_000


def recommend(priority: str, wants_live_voice: bool) -> dict:
    """priority: quality | balance | budget | free"""
    provider, model, why = {
        "quality": ("anthropic", "claude-opus-5-6",
                    "Prioriza el criterio: es la opción pensada para razonar, cuestionarte y encadenar herramientas."),
        "balance": ("anthropic", "claude-sonnet-5-6",
                    "Cuesta la mitad que Opus y sirve para el uso diario con herramientas."),
        "budget": ("openai", "gpt-6-luna",
                   "0,10 $ / 0,50 $ por millón de tokens, y la misma clave activa la voz en directo y la memoria semántica."),
        "free": ("gemini", "gemini-3.8-flash",
                 "Google ofrece nivel gratuito para este modelo. Revisa sus condiciones de uso de datos."),
    }[priority]
    notes = []
    if wants_live_voice and provider != "openai":
        notes.append("La voz en directo usa GPT-Live, así que necesitarás además una clave de OpenAI "
                     f"(unos {LIVE_USD_PER_MINUTE} $ por minuto hablado). Sin ella se usa la voz del teléfono, gratis.")
    if provider != "openai":
        notes.append("Con una clave de OpenAI la memoria usa también búsqueda semántica; sin ella, por palabras.")
    return {"provider": provider, "model": model, "why": why, "notes": notes}
