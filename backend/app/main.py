import logging
from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from fastapi.staticfiles import StaticFiles
from sqlalchemy import text

from . import speech
from .api import router
from .config import get_settings
from .db import Session, create_schema, engine

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")
logging.getLogger("httpx").setLevel(logging.WARNING)


@asynccontextmanager
async def lifespan(_: FastAPI):
    await create_schema()
    yield
    await speech.close()
    await engine.dispose()


settings = get_settings()
app = FastAPI(title="Orvian", lifespan=lifespan, docs_url=None if settings.env == "production" else "/docs",
              redoc_url=None, openapi_url=None if settings.env == "production" else "/openapi.json")
if origins := [o.strip() for o in settings.cors_origins.split(",") if o.strip()]:
    app.add_middleware(CORSMiddleware, allow_origins=origins, allow_methods=["*"], allow_headers=["*"])
app.include_router(router)


@app.get("/health")
async def health():
    async with Session() as db:
        await db.execute(text("SELECT 1"))
    return {"status": "ok"}


# Versión web ya compilada: va al final para no tapar la API
if (web := Path(__file__).parent.parent / "web").is_dir():
    app.mount("/", StaticFiles(directory=web, html=True), name="web")
