# Analyzer MCP Service

The clinical tool server behind the [Analyzer Service](../Analyzer%20Service/README.md)'s
agent. It used to be spawned as a stdio subprocess of the analyzer. Now it is a separate
service, so each one can be built, deployed, scaled and restarted on its own.

- **Transport:** MCP streamable HTTP at `/mcp`. It runs stateless, so a restart never
  leaves the analyzer holding a session ID the server no longer knows.
- **Health:** `GET /health` returns `{"status": "ok"}`.
- **Default port:** 8001.

## Tools

| Tool | What it does |
|---|---|
| `classify_lab_result` | Numeric result vs. a range (row-supplied or curated) → Normal / Warning / Critical |
| `classify_qualitative_result` | Urine-strip style values (`Negatif`, `1+`, …) |
| `check_unit_compatibility` | Reported unit vs. the curated range's unit; returns a conversion factor |
| `reference_range_lookup` | LLM fallback for unknown tests, scale-checked before it is trusted |
| `translate_to_english` | Batched translation of field values (the source data is Turkish) |
| `pubmed_search` / `web_search` | Grounding sources |
| `search_clinical_context` | PubMed (strict, then loose), then web search |
| `explain_result` / `get_next_steps` | LLM explanation and a recommended next step |
| `answer_followup` | Chat answers grounded in the analysed panel |

## Running

```bash
py -3.12 -m venv venv
./venv/Scripts/python.exe -m pip install -r requirements.txt
cp .env.example .env            # LLM provider key: the tools make the LLM calls
./venv/Scripts/python.exe -m app.server
```

Run it from this directory, so that the `app` package can be imported.
`MCP_TRANSPORT=stdio` serves the same tools over stdio, which is useful with an MCP
inspector.

**Docker:**

```bash
docker build -t analyzer-mcp-service analyzerMcpService
docker run --env-file analyzerMcpService/.env -p 8001:8001 analyzer-mcp-service
```

`docker compose up --build` at the repository root runs this service and the analyzer
together. Only the analyzer is published; this service is reachable only on the compose
network.

## Configuration

| Variable | Default | Purpose |
|---|---|---|
| `HOST` / `PORT` | `127.0.0.1` / `8001` | Bind address. The image sets `HOST=0.0.0.0` |
| `MCP_TRANSPORT` | `streamable-http` | Or `stdio` |
| `MCP_ALLOWED_HOSTS` | *(blank)* | Comma-separated Host headers to accept, e.g. `analyzer-mcp:*`. Blank turns off the DNS-rebinding check, which is fine on an internal network. Set it if the port is exposed more widely |
| `LLM_PROVIDER`, `GROQ_API_KEY`, … | | Same as the analyzer's; see `.env.example` |

On the analyzer side, set `MCP_SERVER_URL` (default `http://127.0.0.1:8001/mcp`),
`MCP_CONNECT_TIMEOUT` (how long startup waits for this service, default 60s) and
`MCP_READ_TIMEOUT` (the longest a single tool call may take, default 600s).

## Tests

```bash
./venv/Scripts/python.exe -m pip install -r requirements-dev.txt
./venv/Scripts/python.exe -m pytest
```

The tests cover classification, validation of LLM-supplied ranges, and unit
compatibility. They make no network calls.

## Note on `llm.py`

`app/llm.py` is a copy of the analyzer's. The analyzer still needs its own copy for PDF
extraction. Sharing one module would mean one image depending on the other's source
tree, which is the coupling this split removes. If you change one copy, change the
other too.
