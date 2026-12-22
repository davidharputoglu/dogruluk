# Image unique multi-arch :
#   linux/amd64                PC Linux / Windows (Docker Desktop / WSL2)
#   linux/arm/v7               Raspberry Pi 3 (ARMv7, 32 bits)
#   linux/arm64                Raspberry Pi 4/5, ARM64
# Construire : docker buildx build --platform linux/amd64,linux/arm/v7,linux/arm64 -t dogruluk .
FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    VDF_HOST=0.0.0.0 \
    VDF_PORT=8000 \
    VDF_DATA_DIR=/data \
    VDF_EXPORT_DIR=/exports \
    VDF_EDITION=public \
    VDF_APP_NAME="" \
    VDF_DOMAIN="" \
    VDF_IN_DOCKER=1 \
    VDF_AUTO_UPDATE=1

WORKDIR /srv/app

# Toutes les dépendances ont des roues pour amd64, arm64 et arm/v7 :
# aucune compilation n'est nécessaire, l'image reste légère pour le Raspberry Pi 3.
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app ./app

RUN mkdir -p /data /exports
VOLUME ["/data", "/exports"]
EXPOSE 8000

HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/api/info', timeout=4)" || exit 1

CMD ["python", "-m", "uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]
