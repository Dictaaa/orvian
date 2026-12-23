# Arranca Orvian en este PC y lo abre en el navegador. No necesita Flutter ni Android Studio.
# Tus datos, secretos y dependencias quedan en %USERPROFILE%\.orvian (cambiable con ORVIAN_HOME).
$ErrorActionPreference = 'Stop'
$backend = Join-Path $PSScriptRoot 'backend'
$data = if ($env:ORVIAN_HOME) { $env:ORVIAN_HOME } else { Join-Path $env:USERPROFILE '.orvian' }
$python = Join-Path $data 'venv\Scripts\python.exe'
$url = 'http://localhost:8000'
$env:PYTHONUTF8 = '1'

function Test-Orvian {
    try { return (Invoke-RestMethod "$url/health" -TimeoutSec 2).status -eq 'ok' } catch { return $false }
}

if (Test-Orvian) { Write-Host 'Orvian ya estaba en marcha.'; Start-Process $url; exit }
New-Item -ItemType Directory -Force $data | Out-Null

$requirements = Join-Path $backend 'requirements.txt'
$stamp = Join-Path $data 'requirements.instalado'
$hash = (Get-FileHash $requirements).Hash
if (-not (Test-Path $python) -or -not (Test-Path $stamp) -or (Get-Content $stamp) -ne $hash) {
    Write-Host 'Primera vez: instalando dependencias. Puede tardar unos 10 minutos; no cierres la ventana.'
    & py -3.12 -m venv (Join-Path $data 'venv')
    if ($LASTEXITCODE) { throw 'Hace falta Python 3.12: https://www.python.org/downloads/' }
    & $python -m pip install --quiet --disable-pip-version-check -r $requirements
    if ($LASTEXITCODE) { throw 'No se pudieron instalar las dependencias. Revisa la conexión a Internet.' }
    Set-Content $stamp $hash
}

$config = Join-Path $data '.env'
if (-not (Test-Path $config)) {
    Push-Location $backend
    try { $keys = & $python -m app.keys } finally { Pop-Location }
    if ($LASTEXITCODE) { throw 'No se pudieron generar los secretos.' }
    $lines = Get-Content (Join-Path $backend '.env.example') -Encoding UTF8 |
        Where-Object { $_ -notmatch '^ORVIAN_(JWT_SECRET|ENCRYPTION_KEY)=' }
    [IO.File]::WriteAllLines($config, [string[]](@($keys) + $lines))
}

# 127.0.0.1: solo se puede entrar desde este PC
$server = Start-Process $python -WorkingDirectory $data -NoNewWindow -PassThru -ArgumentList @(
    '-m', 'uvicorn', 'app.main:app', '--app-dir', "`"$backend`"", '--host', '127.0.0.1', '--port', '8000', '--log-level', 'warning')
for ($i = 0; $i -lt 60 -and -not $server.HasExited -and -not (Test-Orvian); $i++) { Start-Sleep 1 }
if ($server.HasExited -or -not (Test-Orvian)) { throw 'El servidor no arrancó. ¿Está ocupado el puerto 8000?' }
Write-Host "Orvian funciona en $url. Deja esta ventana abierta; al cerrarla se detiene."
if (-not $env:ORVIAN_NO_BROWSER) { Start-Process $url }
$server.WaitForExit()
