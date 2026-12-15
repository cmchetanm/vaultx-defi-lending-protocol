# Build context: repository root (uv workspace). One image, two roles: `run` (indexer) and `worker`.
FROM python:3.12.16-slim-bookworm
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 UV_LINK_MODE=copy UV_PROJECT_ENVIRONMENT=/opt/venv
# apply Debian security fixes released after the base image was built (Trivy fails on fixed HIGH CVEs)
RUN apt-get update && apt-get upgrade -y --no-install-recommends && rm -rf /var/lib/apt/lists/*
RUN pip install --no-cache-dir uv==0.13.7 && useradd --create-home --uid 10001 app
WORKDIR /srv
COPY pyproject.toml uv.lock .python-version ./
COPY apps/api/pyproject.toml apps/api/pyproject.toml
COPY packages/vaultx-db packages/vaultx-db
COPY services/indexer services/indexer
RUN uv sync --frozen --no-dev --package vaultx-indexer
ENV PATH="/opt/venv/bin:$PATH"
USER app
EXPOSE 9101 9102
ENTRYPOINT ["vaultx-indexer"]
CMD ["run"]
