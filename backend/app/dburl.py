"""Adapta la dirección de Postgres tal como la entregan los proveedores (Neon, Render...) a la que usa el servidor."""
import ssl

from sqlalchemy.engine import make_url


def connection(url: str) -> tuple[str, dict]:
    """Devuelve la dirección para SQLAlchemy y los argumentos de create_async_engine."""
    u = make_url(url)
    if u.get_backend_name() not in ("postgresql", "postgres"):
        return url, {}
    query = dict(u.query)
    mode = query.pop("sslmode", None) or query.pop("ssl", None)
    query.pop("channel_binding", None)  # opción de libpq: asyncpg no la conoce
    host = u.host
    if host and host.endswith(".neon.tech"):
        # Un solo proceso con su propio grupo de conexiones: la dirección directa evita PgBouncer
        name, _, rest = host.partition(".")
        host, mode = f"{name.removesuffix('-pooler')}.{rest}", mode or "require"
    args: dict = {"timeout": 30}  # Neon tarda un poco en despertar
    if mode and mode not in ("disable", "allow", "prefer"):
        args["ssl"] = ssl.create_default_context()  # cifra y comprueba el certificado
    u = u.set(drivername="postgresql+asyncpg", host=host, query=query)
    return u.render_as_string(hide_password=False), {"connect_args": args, "pool_size": 5, "pool_recycle": 280}
