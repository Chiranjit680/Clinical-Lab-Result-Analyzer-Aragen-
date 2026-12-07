# Analyzer MCP Service — the clinical tool server the Analyzer Service's agent
# calls over MCP streamable HTTP.
#
# Build context is this directory:
#   docker build -t analyzer-mcp-service analyzerMcpService

FROM python:3.12-slim

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PIP_NO_CACHE_DIR=1

WORKDIR /app

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app ./app

# 0.0.0.0 so other containers can reach it. The MCP endpoint is /mcp.
ENV HOST=0.0.0.0 \
    PORT=8001 \
    MCP_TRANSPORT=streamable-http

EXPOSE 8001

RUN useradd --create-home --uid 10001 appuser \
    && chown -R appuser:appuser /app
USER appuser

HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
    CMD python -c "import os,urllib.request; urllib.request.urlopen('http://127.0.0.1:' + os.environ.get('PORT','8001') + '/health')"

CMD ["python", "-m", "app.server"]
