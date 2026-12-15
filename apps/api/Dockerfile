# Build context: repository root (uv workspace).
FROM python:3.12.16-slim-bookworm
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 UV_LINK_MODE=copy UV_PROJECT_ENVIRONMENT=/opt/venv
# apply Debian security fixes released after the base image was built (Trivy fails on fixed HIGH CVEs)
RUN apt-get update && apt-get upgrade -y --no-install-recommends && rm -rf /var/lib/apt/lists/*
RUN pip install --no-cache-dir uv==0.13.7 && useradd --create-home --uid 10001 app
WORKDIR /srv
COPY pyproject.toml uv.lock .python-version ./
COPY apps/api apps/api
COPY packages/vaultx-db packages/vaultx-db
# workspace member manifests must exist for a --frozen sync, even when not installed
COPY services/indexer/pyproject.toml services/indexer/pyproject.toml
RUN uv sync --frozen --no-dev --package vaultx-api
ENV PATH="/opt/venv/bin:$PATH"
USER app
EXPOSE 8000
HEALTHCHECK --interval=10s --timeout=3s CMD python -c "import urllib.request;urllib.request.urlopen('http://127.0.0.1:8000/healthz')"
CMD ["uvicorn", "vaultx_api.main:create_app", "--factory", "--host", "0.0.0.0", "--port", "8000"]
