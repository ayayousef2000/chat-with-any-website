# syntax=docker/dockerfile:1

# Both base images are pinned to exact digests, like the actions in .github/workflows. Dependabot proposes updates.

# uv, the tool that installs the locked dependencies (0.12.23)
FROM ghcr.io/astral-sh/uv:0.13.13@sha256:b22461f453ec935bce4a4c3f81f6a0b108868936a28d19ba268187a561bb27af AS uv

# --- Build stage: install the locked runtime dependencies and the app into a virtual environment ---------------------
# python 3.14.8
FROM python:3.14.10-slim-trixie@sha256:f57c4c23b985d95deea5bc5249e2f9c8a512b4cc9d5d3fd31900cbd2f5f0a604 AS builder

COPY --from=uv /uv /uvx /bin/

ENV UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_PYTHON_DOWNLOADS=never

WORKDIR /app

# Dependencies first, so that this layer is reused when only the app code changes.
COPY pyproject.toml uv.lock ./
RUN --mount=type=cache,target=/root/.cache/uv \
    uv sync --locked --no-dev --no-install-project

# Then the app itself, installed as a regular package (not editable), so the final image needs no source tree.
COPY README.md LICENSE ./
COPY app ./app
RUN --mount=type=cache,target=/root/.cache/uv \
    uv sync --locked --no-dev --no-editable

# --- Final stage: only the virtual environment, run as an unprivileged user ----------------------------------------
FROM python:3.14.10-slim-trixie@sha256:f57c4c23b985d95deea5bc5249e2f9c8a512b4cc9d5d3fd31900cbd2f5f0a604 AS runtime

RUN groupadd --system --gid 10001 app \
    && useradd --system --uid 10001 --gid app --no-create-home --shell /usr/sbin/nologin app

ENV PATH="/app/.venv/bin:$PATH" \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1

WORKDIR /app

COPY --from=builder --chown=app:app /app/.venv /app/.venv

# The usage records of stored pages (STATE_DB_PATH, data/state.db) live here. Mount a volume to keep them.
RUN mkdir /app/data && chown app:app /app/data
VOLUME ["/app/data"]

USER app

EXPOSE 8000

# The /health endpoint answers at once and calls no outside service. The port is the PORT that hosting platforms
# set (Render does), or 8000.
HEALTHCHECK --interval=30s --timeout=5s --start-period=40s --retries=3 \
    CMD ["python", "-c", "import os, urllib.request; urllib.request.urlopen('http://127.0.0.1:%s/health' % os.environ.get('PORT', '8000'), timeout=3)"]

# Settings come from environment variables (see .env.example); no .env file is copied into the image.
# Behind a proxy, set FORWARDED_ALLOW_IPS to the proxy's address so that each visitor's own address is used for the
# limits per visitor; uvicorn reads that variable.
# The application writes its own request line (with a request id and the time taken), so the server's is switched off.
CMD ["sh", "-c", "exec uvicorn app.main:app --host 0.0.0.0 --port ${PORT:-8000} --no-access-log"]
