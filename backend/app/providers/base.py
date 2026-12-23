"""Contrato común de los cerebros de IA.

El agente solo conoce estos tipos. Añadir un proveedor = un archivo con una clase que implemente
`LLMProvider` más su entrada en `catalog.py`.
"""
from collections.abc import AsyncIterator
from dataclasses import dataclass, field
from typing import Any, Protocol


@dataclass
class ToolSpec:
    name: str
    description: str
    schema: dict


@dataclass
class ToolCall:
    id: str
    name: str
    args: dict


@dataclass
class ToolResult:
    call_id: str
    name: str
    content: str
    is_error: bool = False


@dataclass
class Msg:
    """Mensaje neutral. `native` guarda el contenido exacto del proveedor que lo generó, que debe
    devolverse sin cambios al continuar una cadena de herramientas (razonamiento firmado, etc.).
    Si entre medias se cambia de proveedor, el adaptador reconstruye el mensaje desde lo neutral."""

    role: str  # user | assistant | tool
    text: str = ""
    calls: list[ToolCall] = field(default_factory=list)
    results: list[ToolResult] = field(default_factory=list)
    native: tuple[str, Any] | None = None

    def native_for(self, key: str):
        return self.native[1] if self.native and self.native[0] == key else None


@dataclass
class Request:
    model: str
    system: str
    messages: list[Msg]
    tools: list[ToolSpec] = field(default_factory=list)
    effort: str = "low"  # low | medium | high
    max_tokens: int = 16000


@dataclass
class TextDelta:
    text: str


@dataclass
class Finished:
    message: Msg
    input_tokens: int = 0
    cached_tokens: int = 0
    output_tokens: int = 0
    refused: bool = False
    truncated: bool = False


class ProviderError(Exception):
    """Error presentable. `auth` indica que la clave no sirve."""

    def __init__(self, message: str, *, auth: bool = False):
        super().__init__(message)
        self.auth = auth


class LLMProvider(Protocol):
    id: str

    def stream(self, req: Request) -> AsyncIterator[TextDelta | Finished]: ...

    async def list_models(self) -> list[str]: ...

    async def embed(self, texts: list[str]) -> tuple[str, list[list[float]]] | None:
        """(modelo, vectores) o None si el proveedor no ofrece embeddings."""
        ...

    async def close(self) -> None: ...
