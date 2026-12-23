"""Control de costes: registro por llamada y presupuesto diario por usuario."""
from sqlalchemy import func, select

from .config import get_settings
from .db import Session, Usage, now
from .providers.base import Finished
from .providers.catalog import LIVE_MODEL, LIVE_USD_PER_MINUTE, cost_usd

FISH_USD_PER_MILLION_BYTES = 15.0


async def record(user_id: str, provider: str, model: str, purpose: str, f: Finished) -> None:
    async with Session() as db:
        db.add(Usage(user_id=user_id, provider=provider, model=model, purpose=purpose, input_tokens=f.input_tokens,
                     cached_tokens=f.cached_tokens, output_tokens=f.output_tokens,
                     cost_usd=cost_usd(provider, model, f.input_tokens, f.cached_tokens, f.output_tokens)))
        await db.commit()


async def record_voice(user_id: str, seconds: float) -> None:
    async with Session() as db:
        db.add(Usage(user_id=user_id, provider="openai", model=LIVE_MODEL, purpose="voice", seconds=seconds,
                     cost_usd=seconds / 60 * LIVE_USD_PER_MINUTE))
        await db.commit()


async def record_speech(user_id: str, model: str, size: int) -> None:
    async with Session() as db:
        db.add(Usage(user_id=user_id, provider="fish", model=model, purpose="speech", input_tokens=size,
                     cost_usd=size / 1e6 * FISH_USD_PER_MILLION_BYTES))
        await db.commit()


async def spent_today(user_id: str) -> float:
    start = now().replace(hour=0, minute=0, second=0, microsecond=0)
    async with Session() as db:
        return float(await db.scalar(select(func.coalesce(func.sum(Usage.cost_usd), 0)).where(
            Usage.user_id == user_id, Usage.created_at >= start)))


async def over_budget(user_id: str) -> bool:
    return await spent_today(user_id) >= get_settings().daily_budget_usd
