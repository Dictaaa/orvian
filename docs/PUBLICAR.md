# Publicar Orvian gratis: GitHub + Render + Neon

Todo lo que pide una clave se pega en la web de cada servicio. No escribas claves en los archivos ni en el chat.

## 1. GitHub: el código
1. Crea una cuenta en https://github.com.
2. Arriba a la derecha: **+ > New repository**. Nombre `orvian`, marca **Private** y no añadas ningún archivo. **Create repository**.
3. Sube esta carpeta a ese repositorio.

## 2. Neon: tus datos
1. Crea una cuenta en https://neon.com con el plan **Free**.
2. Crea un proyecto llamado `orvian`, en una región **AWS del este de EE. UU. (N. Virginia)**, la más cercana al servidor.
3. Pulsa **Connect** y copia la dirección que empieza por `postgresql://`. Lleva la contraseña dentro: trátala como una clave.

## 3. Render: el servidor
1. Crea una cuenta en https://render.com entrando con GitHub.
2. **New > Blueprint** y **Connect** junto al repositorio `orvian`.
3. Rellena lo que pide:

| Casilla | Qué pegar |
|---|---|
| `ORVIAN_DATABASE_URL` | La dirección de Neon, tal cual |
| `ORVIAN_SIGNUP_EMAILS` | El correo con el que entrarás en Orvian. Nadie más podrá crear cuenta |
| `ORVIAN_FISH_API_KEY` | Tu clave de Fish Audio |

4. **Deploy Blueprint**. La primera vez tarda varios minutos. Al acabar verás tu dirección: `https://....onrender.com`.

Si Render te pide una tarjeta, no la pongas: el plan elegido es el gratuito.

## 4. Los teléfonos
Abre tu dirección, pulsa **Crear una cuenta** con el correo del paso anterior y pon tu clave de Gemini en Configuración > Cerebro.

- **iPhone**: en Safari, Compartir > **Añadir a pantalla de inicio**.
- **Android sin APK**: en Chrome, menú > **Añadir a pantalla de inicio**.

## 5. El APK de Android
1. En GitHub, dentro de tu repositorio: **Actions > APK de Android > Run workflow**.
2. Escribe la dirección de Render y confirma.
3. Cuando termine, abre esa ejecución y descarga `orvian-apk`. Es un ZIP con `app-release.apk` dentro.
4. Pásalo al teléfono, ábrelo y permite instalar desde ese origen.

Cada compilación lleva una firma distinta: para actualizar, desinstala antes la versión anterior. No pierdes conversaciones ni memoria,
que están en Neon.

## Qué esperar del plan gratuito
- Tras 15 minutos sin uso el servidor se duerme. La primera apertura puede tardar uno o dos minutos.
- Neon incluye 1 GB y 100 horas de cómputo al mes.
- Si borras el servicio de Render se pierde la clave que cifra tus credenciales: habría que volver a poner la de Gemini.
