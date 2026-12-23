# Orvian

Asistente personal con voz, memoria y acciones para Android e iOS. App en Flutter y backend en Python.
Decisiones y límites: [docs/ARQUITECTURA.md](docs/ARQUITECTURA.md). Mensajes: [docs/PROTOCOLO.md](docs/PROTOCOLO.md).

> En Windows, coloca el proyecto en una ruta corta, como `C:\dev\orvian`. Con rutas largas la compilación de Flutter falla.

## Uso rápido en el PC

Haz doble clic en `Iniciar Orvian.cmd`. Solo necesita Python 3.12: instala lo demás, arranca el servidor y abre
http://localhost:8000 en el navegador. Usa Chrome o Edge para la voz. Tus datos y el `.env` quedan en `%USERPROFILE%\.orvian`.

`backend/web` es la app ya compilada. Para renovarla tras cambiar el código, desde `app`:

```powershell
flutter build web --release --no-web-resources-cdn --dart-define=ORVIAN_SERVER=http://localhost:8000 -o ../backend/web
```

## 1. Backend

Necesita Python 3.12. Desde `backend`:

```powershell
py -3.12 -m venv .venv
.venv\Scripts\python -m pip install -r requirements.txt
Copy-Item .env.example .env
.venv\Scripts\python -m app.keys
```

El último comando muestra dos secretos: pégalos en `.env`. Después arranca el servidor:

```powershell
.venv\Scripts\python -m uvicorn app.main:app --host 0.0.0.0 --port 8000
```

`0.0.0.0` lo hace visible en tu red local para el teléfono. Usa solo un proceso (sin `--workers`).

## 2. App

Necesita Flutter y, para Android, Android Studio con su SDK. Desde `app`, con el teléfono conectado:

```powershell
flutter run
```

En la pantalla de entrada pulsa **Cambiar servidor** y escribe `http://IP-DE-TU-PC:8000` (`http://10.0.2.2:8000` en el emulador).
HTTP solo funciona en depuración y en la red local; la versión final exige HTTPS. iOS se compila en un Mac con Xcode.

Para verla en el navegador, sin acciones del teléfono ni notificaciones:

```powershell
flutter run -d chrome --web-port 5555 --dart-define=ORVIAN_SERVER=http://localhost:8000
```

## 3. Claves

| Para | Dónde se consigue | Dónde se pone |
|---|---|---|
| Pensar (basta una) | [Claude](https://platform.claude.com), [OpenAI](https://platform.openai.com/api-keys) o [Gemini](https://aistudio.google.com/apikey) | En la app, en Configuración > Cerebro, o en `.env` |
| Voz natural | Fish Audio | `ORVIAN_FISH_API_KEY` en el `.env` del servidor |
| Voz en directo y memoria por significado | OpenAI | Igual |
| Buscar en Internet | [Tavily](https://app.tavily.com) | `ORVIAN_TAVILY_API_KEY` |
| Vídeos (opcional) | YouTube Data API v3 en Google Cloud | `ORVIAN_YOUTUBE_API_KEY` |
| Calendar y Gmail | Ver abajo | `ORVIAN_GOOGLE_CLIENT_ID` y `_SECRET` |
| Hermes (opcional) | [Su servidor de API](https://hermesagent.com/docs/user-guide/features/api-server) | `ORVIAN_HERMES_*` |

**Google**: en Google Cloud crea un proyecto, activa Calendar API y Gmail API, configura la pantalla de consentimiento añadiendo tu
correo como usuario de prueba y crea un cliente OAuth de tipo «Aplicación web» con la redirección
`{ORVIAN_PUBLIC_URL}/v1/google/callback`. Reinicia el servidor y pulsa Conectar en Configuración. Con `ORVIAN_PUBLIC_URL` en
`localhost` el teléfono no podrá volver del permiso: usa un dominio con HTTPS.

## 4. Pruebas

```powershell
.venv\Scripts\python -m pip install -r requirements-dev.txt
.venv\Scripts\python run_tests.py
```

```powershell
flutter test
```

## 5. Producción

**En el móvil, sin tiendas ni compilar.** Con el servidor publicado en HTTPS, abre su dirección en el teléfono y añádela a la pantalla
de inicio: en Android, Chrome > menú > «Añadir a pantalla de inicio»; en iPhone, Safari > Compartir > «Añadir a pantalla de inicio».
Esta versión conversa, habla y recuerda. No abre apps, ni pone alarmas, ni avisa con la app cerrada: eso exige la app nativa.

**Publicar gratis en Render y Neon, y obtener el APK.** Paso a paso en [docs/PUBLICAR.md](docs/PUBLICAR.md).

**Publicar en Fly.io.** `backend/` trae `Dockerfile` y `fly.toml` (cambia `CAMBIAR` por el nombre de tu app). Las claves se cargan con
`fly secrets`, nunca en esos archivos. SQLite en su disco basta con una sola máquina; para más, usa Postgres. Antes de publicar,
compila la web sin `ORVIAN_SERVER` y cópiala a `backend/web`.

`ORVIAN_ENV=production`, HTTPS delante del servidor y `ORVIAN_ALLOW_SIGNUP=false` cuando
hayas creado tus cuentas. En Android falta tu firma: `android/app/build.gradle.kts` usa la de depuración.

## Estado

**Probado**: backend con pruebas automáticas y proveedores simulados; app en navegador contra el backend real.

**Escrito y sin probar**:

- Compilación en Android y en iOS, y todo lo nativo: abrir apps, alarmas, avisos programados.
- Conexión con cuentas reales de IA, Tavily, Google y Hermes.
- Voz con micrófono real, y la voz natural en un teléfono.
- Publicación en Render, conexión con Neon y compilación del APK en GitHub. Las pruebas del servidor sí pasan en Postgres 16.

**No implementado**:

- Notificaciones push desde el servidor (Firebase). Los recordatorios sí avisan con la app cerrada: se programan en el teléfono.
- Guardar el audio de las conversaciones; se guarda el texto.
- En iOS, eventos en el calendario del sistema y alarmas con AlarmKit.
- Interrumpir hablando con la voz natural o la del teléfono; se interrumpe con un toque.
- Aprobaciones intermedias de Hermes.
- Migraciones de base de datos, copias automáticas y varios procesos.
