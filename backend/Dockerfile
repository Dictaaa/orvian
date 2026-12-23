FROM python:3.12-slim
WORKDIR /srv
ENV PYTHONUNBUFFERED=1 FORWARDED_ALLOW_IPS=*
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY app app
RUN python -m compileall -q app
COPY web web
# Un solo proceso: el canal en tiempo real y los límites viven en memoria
CMD ["sh", "-c", "exec python -m uvicorn app.main:app --host 0.0.0.0 --port ${PORT:-8080} --proxy-headers --log-level warning"]
