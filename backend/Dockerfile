FROM python:3.13-slim
WORKDIR /app
RUN pip install --no-cache-dir 'Flask>=3.1,<4' 'gunicorn>=23,<26' \
    && useradd --system --uid 10001 vault \
    && mkdir /data && chown vault:vault /data
COPY --chmod=0644 vps.py records.py ./
USER vault
ENV PYTHONDONTWRITEBYTECODE=1
CMD ["gunicorn", "--bind=0.0.0.0:8080", "--workers=2", "--timeout=30", "vps:app"]
