# Arquitectura de Orvian

Precios y condiciones consultados el 23 de diciembre de 2026.

```
App Flutter ──REST + WebSocket──> Backend FastAPI ──> Claude, OpenAI o Gemini
   │                                  ├──> Tavily, YouTube, Google Calendar, Gmail
   │                                  └──> Hermes Agent (opcional)
   └──audio WebRTC──> OpenAI GPT-Live (sesión abierta por el backend, que la controla en paralelo)
```

La app no contiene claves ni decide qué hacer: escucha, muestra y ejecuta acciones del teléfono. El agente vive en el backend.

## Decisiones

| Decisión | Motivo | Alternativa descartada |
|---|---|---|
| Flutter y Riverpod | Una base para Android e iOS; shaders en GPU para el núcleo | Nativo por duplicado |
| FastAPI | SDK oficiales de los tres proveedores en Python; streaming y WebSocket asíncronos | Node: válido, sin ventaja aquí |
| Agente propio | Aislamiento por usuario, cambio de proveedor y confirmaciones bajo control | Hermes como núcleo (ver abajo) |
| SQLite en desarrollo, Postgres en producción | Arranca sin instalar nada; producción lo exige y el servidor lo comprueba | Base vectorial aparte: innecesaria con miles de recuerdos por usuario |
| Sin Redis ni colas | Un solo proceso basta para empezar | Harán falta al pasar a varios procesos |

## Hermes Agent

Es un proyecto MIT en Python con memoria, herramientas y una API compatible con OpenAI. **No se usa como agente central**:

- Su API da acceso a todas sus herramientas, incluida la terminal. Un fallo o una inyección de instrucciones afectaría al servidor.
- Aísla usuarios con un perfil por persona y guarda la memoria en archivos. No encaja con una app con muchas cuentas.
- No resuelve las acciones del teléfono ni la voz en tiempo real.

Sí aporta en trabajos largos con ordenador. Se integra como la herramienta `hermes_task`, solo para los correos de
`ORVIAN_HERMES_ALLOWED_EMAILS` y siempre con confirmación. Si Hermes pide a su vez una aprobación, Orvian cancela el encargo y lo dice.

## Voz

| Opción | Coste publicado | Valoración |
|---|---|---|
| **GPT-Live** (elegida) | 0,05 $/min activo | Escucha y habla a la vez, admite interrupciones y delega en nuestro agente con cualquier cerebro |
| GPT Realtime 2.1 | 32 $ / 64 $ por millón de tokens de audio | Muy buena, pero el cerebro es siempre el suyo |
| Gemini Live | desde unos 0,023 $/min; nivel gratuito | La más barata; candidata para un segundo adaptador |
| ElevenLabs Agents | 0,08 $/min más el modelo | Voces excelentes, más cara y con otro proveedor en medio |
| **Voz natural** (Fish Audio `s3-pro-free`) | 0 $ con uso razonable, para pruebas; `s3-pro`: 15 $ por millón de bytes | Escucha el dispositivo y habla Fish. Por turnos; se interrumpe tocando |
| **Voz del teléfono** (alternativa gratuita) | 0 $ | Continua por turnos; se interrumpe tocando, no hablando |

En directo, el audio va del teléfono a OpenAI y el backend atiende las delegaciones. Así, hablando o escribiendo, el agente, la
memoria y los permisos son los mismos. Sin clave de OpenAI se usa la voz natural y, si tampoco la hay o falla, la del teléfono.

La voz natural va frase a frase: la app pide `POST /v1/speech`, el servidor llama a Fish con su clave y devuelve el audio. Las
dos primeras frases en cola se piden por adelantado. Fish cobra como `s3-pro` cualquier modelo mal escrito, así que el servidor
solo admite dos nombres. Las voces son del catálogo público de Fish y ninguna imita a una persona conocida.

## Memoria

1. **Corto plazo**: los últimos turnos; al crecer, los antiguos se resumen.
2. **Largo plazo**: tras cada conversación se extraen hechos con tipo (perfil, preferencia, proyecto, objetivo, hábito, decisión). Un dato nuevo sustituye al que contradice.
3. **Recuperación**: híbrida, por significado (embeddings de OpenAI) y por palabras. Sin clave de OpenAI, solo por palabras.
4. **Historial**: el agente puede buscar en conversaciones pasadas.

Todo se ve, corrige, exporta y borra desde la app. Cada consulta filtra por usuario, y las pruebas verifican que una cuenta no lee datos de otra.

## Seguridad

- Contraseñas con Argon2, acceso de 15 minutos y token de renovación de un solo uso. Si se reutiliza, se cierran las sesiones.
- Claves de proveedores y permisos de Google cifrados en la base de datos. La app solo ve los últimos caracteres.
- Límite de intentos y presupuesto diario por usuario.
- Contenido externo tratado como datos: solo se abren enlaces dados por el usuario o hallados en una búsqueda.
- Calendario, borradores de Gmail, borrado de recuerdos y Hermes piden confirmación en pantalla. Gmail nunca envía.

## Límites de Android e iOS

| Petición | Android | iOS | Alternativa |
|---|---|---|---|
| Abrir cualquier app | Sí, las que tienen icono | Solo las de una lista con enlace conocido | |
| Reproducir en Spotify | Abre la búsqueda | Igual | Pulsar reproducir |
| Enviar WhatsApp o SMS | Mensaje preparado | Igual | Pulsar enviar |
| Alarma del reloj | Sí | No permitido | Recordatorio de Orvian; AlarmKit (iOS 26) más adelante |
| Abrir la cámara | Sí | Sin enlace público | |
| Escucha permanente | No | No | Abrir la app |
| Pulsar botones en otras apps | No se usa | Imposible | |

**Accesibilidad en Android**: Google Play prohíbe usar AccessibilityService para que una app planifique y ejecute acciones por su
cuenta, y los asistentes no cuentan como herramienta de accesibilidad. Usarlo supondría la retirada. **AppFunctions** (Android 16)
es la vía oficial futura, aún experimental y con permisos restringidos.

## Estructura

```
backend/app/
  agent.py  voice.py  speech.py  memory.py  persona.py    bucle del agente, voz, memoria, carácter
  providers/                                   un adaptador por proveedor y el catálogo con precios
  tools/                                       internet, tareas, teléfono, Google, Hermes
  api.py  hub.py  security.py  usage.py  db.py
app/lib/
  core/    api, tiempo real, estado del asistente, tema
  voice/   voz en directo y voz del teléfono, con la misma interfaz
  device/  acciones y notificaciones
  ui/      pantallas y núcleo (shaders/core.frag)
```

Añadir un proveedor es escribir un adaptador en `providers/` y registrarlo en `registry.py` y `catalog.py`.

## Riesgos

- **Coste de la voz**: se cobra mientras la sesión está abierta. Hay un máximo de 30 minutos por llamada y presupuesto diario.
- **Google**: los permisos de Gmail son restringidos; publicar la app exige una verificación de Google.
- **Nombre**: no apareció ninguna app de IA llamada Orvian, pero sí una solicitud de marca ORVIAN en India (juguetes) y marcas parecidas (ORVA, ORVANI). Conviene una búsqueda profesional antes de publicar.
- **Datos en Claude Opus 5.6**: requiere retención de 30 días. Si un filtro de seguridad rechaza una petición, Anthropic puede contestar con otro de sus modelos; está activado.

## Copias de seguridad

En producción, copia diaria de Postgres con `pg_dump` y otra **aparte** de `ORVIAN_ENCRYPTION_KEY`: sin ella no se recuperan
las claves guardadas. Aún no hay ningún proceso automático.

## Fases

1. **Hecha**: backend, agente, memoria, proveedores, app, voz, acciones, Google, recordatorios.
2. **Siguiente**: compilar en un Android real, conectar claves reales y ajustar la voz.
3. Notificaciones push (Firebase), migraciones con Alembic, copias automáticas, compilación iOS y calendario nativo en iOS.
4. AlarmKit, AppFunctions, adaptador de Gemini Live, varios procesos con Redis, publicación en tiendas.

## Fuentes

- GPT-Live: https://developers.openai.com/api/docs/guides/live-delegation · precios: https://developers.openai.com/api/docs/pricing
- Gemini: https://aistudio.google.com/docs/pricing · ElevenLabs: https://elevenlabs.io/pricing/api
- Hermes: https://github.com/NousResearch/hermes-agent · https://hermesagent.com/docs/user-guide/features/api-server
- Accesibilidad en Google Play: https://support.google.com/googleplay/android-developer/answer/10964491
- AppFunctions: https://developer.android.com/ai/appfunctions
- Marca: https://www.registerkaro.in/trademark-search/orvian-7860756
