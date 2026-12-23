# Protocolo entre la app y el backend

REST para datos y configuración (`/v1/...`; con el servidor en desarrollo, la referencia completa está en `/docs`) y un único
WebSocket, `/v1/ws`, para conversar. Todos los mensajes son JSON con un campo `type`.

## Inicio

La app abre el socket y envía primero:

```json
{"type": "auth", "token": "<token de acceso>",
 "hello": {"platform": "android", "timezone": "America/Bogota",
           "capabilities": ["open_app", "set_alarm"], "unsupported": {"accion": "motivo"}}}
```

El servidor responde `ready`, o envía `unauthorized` y cierra con el código 4401 si el token no vale. El token nunca viaja en la URL.
`capabilities` decide qué herramientas ve el modelo: en iOS no se le ofrece `set_alarm`, así que no puede prometerla.

## De la app al servidor

| Tipo | Campos | Uso |
|---|---|---|
| `user_message` | `text`, `conversation_id`, `spoken` | Un turno del usuario |
| `cancel` | | Interrumpe la respuesta; se conserva lo ya dicho |
| `result` | `id`, `result` | Respuesta a `device_action` o `confirm` |
| `voice_start` | `sdp`, `conversation_id` | Oferta WebRTC para la voz en directo |
| `voice_stop` | | Termina la voz en directo |
| `ping` | | Cada 20 s |

## Del servidor a la app

| Tipo | Campos |
|---|---|
| `conversation` | `id` |
| `status` | `state: thinking` |
| `delta` | `text` |
| `tool` | `name`, `label`, `state: start, done o error` |
| `device_action` | `id`, `action`, `label`, `params` |
| `confirm` | `id`, `title`, `details[]` |
| `request_expired` | `id` |
| `done` | `text`, `sources[]`, `actions[]`, `provider`, `model` |
| `provider_switched` | `from`, `to`, `reason` |
| `memory_updated` | `items[]` |
| `voice_answer`, `voice_state`, `transcript`, `sources` | Voz en directo |
| `notice`, `cancelled`, `error`, `pong` | |

Códigos de `error`: `no_provider`, `provider_auth`, `provider_error`, `budget`, `refused`, `rate_limit`, `voice_unavailable`,
`internal`.

## Resultado de una acción

`{"status": ..., "detail": ...}`, con uno de estos estados:

- `done`: el sistema aceptó la petición.
- `needs_user`: quedó preparada y falta un gesto del usuario (por ejemplo, pulsar enviar).
- `failed` o `unsupported`: no ocurrió.
- `unknown`: el teléfono no contestó a tiempo. El modelo tiene orden de no darla por hecha.

## Voz natural

`POST /v1/speech` con `{"text": "..."}` (hasta 1500 caracteres) devuelve PCM de 16 bits, mono, 24 kHz. Usa la voz de la
preferencia `speech_voice`. Errores: 404 sin clave de Fish en el servidor, 429 demasiadas frases, 502 fallo de Fish.
