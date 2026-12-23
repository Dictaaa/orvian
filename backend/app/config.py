import os
from functools import lru_cache
from typing import Literal

from pydantic import Field, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_prefix="ORVIAN_", env_file=".env", extra="ignore")

    env: str = "development"
    jwt_secret: str
    encryption_key: str
    public_url: str = "http://localhost:8000"
    database_url: str = "sqlite+aiosqlite:///./orvian.db"
    cors_origins: str = ""
    allow_signup: bool = True
    # Si se indica, solo estos correos (separados por comas) pueden crear cuenta
    signup_emails: str = ""
    daily_budget_usd: float = 3.0

    anthropic_api_key: str = ""
    openai_api_key: str = ""
    gemini_api_key: str = ""

    tavily_api_key: str = ""
    youtube_api_key: str = ""

    fish_api_key: str = ""
    # Lista cerrada: Fish cobra como s3-pro cualquier nombre mal escrito
    fish_model: Literal["s3-pro-free", "s3-pro"] = "s3-pro-free"
    # Id de una voz de Fish elegida por quien instala: pasa a ser la predeterminada
    fish_voice_id: str = Field("", pattern=r"^([0-9a-f]{32})?$")
    fish_voice_name: str = "Personalizada"

    google_client_id: str = ""
    google_client_secret: str = ""

    hermes_url: str = ""
    hermes_api_key: str = ""
    hermes_allowed_emails: str = ""

    access_minutes: int = 15
    refresh_days: int = 60
    max_agent_steps: int = 10
    max_voice_minutes: int = 30

    @model_validator(mode="after")
    def _check(self):
        if len(self.jwt_secret) < 32:
            raise ValueError("ORVIAN_JWT_SECRET falta o es demasiado corto: ejecuta python -m app.keys")
        self.database_url = self.database_url.strip()
        # Render genera base64 normal y Fernet usa la variante para URL: es la misma clave
        self.encryption_key = self.encryption_key.strip().replace("+", "-").replace("/", "_")
        if os.environ.get("RENDER"):
            if "public_url" not in self.model_fields_set:
                self.public_url = os.environ.get("RENDER_EXTERNAL_URL", self.public_url)
            if self.database_url.startswith("sqlite"):
                raise ValueError("Render borra sus archivos al dormirse: pon en ORVIAN_DATABASE_URL la dirección de Neon")
        if self.env == "production":
            if not self.public_url.startswith("https://"):
                raise ValueError("En producción ORVIAN_PUBLIC_URL debe usar https")
        return self

    def may_sign_up(self, email: str) -> bool:
        listed = {e.strip().lower() for e in self.signup_emails.split(",") if e.strip()}
        return self.allow_signup and (not listed or email.lower() in listed)


@lru_cache
def get_settings() -> Settings:
    return Settings()
