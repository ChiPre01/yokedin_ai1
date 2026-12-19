# Yoked In render service.
#
# FFmpeg and DejaVu fonts are installed from Debian so the image needs no
# network access at render time. The application itself is plain Python; there
# is no Node.js anywhere in this image.
FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    RENDER_DATA_DIR=/data \
    RENDER_AUTH_MODE=none

# ffmpeg     - encoding, audio mixing, subtitle burn-in
# fonts-dejavu-core - the subtitle font the ASS stylesheet names, and the
#                     text clips of a Yoked In Studio timeline
# fonts-noto-color-emoji - the emoji shape clips, drawn in colour
#
# Debian's mirrors are read over HTTPS: some networks intercept plain HTTP and
# answer with 410 Gone, which makes an otherwise normal apt install fail.
RUN sed -i 's|URIs: http://|URIs: https://|' /etc/apt/sources.list.d/debian.sources \
    && apt-get -o Acquire::Retries=5 update \
    && apt-get -o Acquire::Retries=5 install -y --no-install-recommends \
        ffmpeg fonts-dejavu-core fonts-noto-color-emoji \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /srv

COPY requirements.txt ./requirements.txt
RUN pip install --no-cache-dir -r requirements.txt

COPY app ./app
COPY tools ./tools
COPY tests ./tests
COPY pytest.ini ./pytest.ini

# Jobs, uploaded audio and finished MP4s all live here. Mounted as a volume by
# docker-compose so restarting the container does not lose a render.
RUN mkdir -p /data/assets /data/jobs /data/tmp
VOLUME ["/data"]

EXPOSE 8080

# The app answers /health without touching the database or FFmpeg.
# The timings are generous on purpose: on a slow laptop a cold start and a
# single request can take several seconds, and a tight timeout flips the
# container to "unhealthy" even though renders are fine.
HEALTHCHECK --interval=30s --timeout=15s --start-period=60s --retries=3 \
    CMD python -c "import urllib.request,sys; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:8080/health', timeout=4).status == 200 else 1)"

CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8080", "--proxy-headers", "--forwarded-allow-ips", "*"]
