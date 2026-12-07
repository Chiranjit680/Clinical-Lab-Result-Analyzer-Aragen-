<#
    Starts the Lab Results Analyzer (MCP tool service + backend + frontend) in one command.

    Usage:  .\run.ps1              start both servers
            .\run.ps1 -Install     force a dependency reinstall first

    MCP      -> http://127.0.0.1:8001   (analyzerMcpService, endpoint /mcp)
    Backend  -> http://127.0.0.1:8000   (FastAPI + LangGraph agent)
    Frontend -> http://localhost:5173   (Vite dev server)

    Press Ctrl+C to stop everything.
#>
param(
    [switch]$Install
)

$ErrorActionPreference = "Stop"
$root = $PSScriptRoot
$repoRoot = Split-Path $root -Parent
$backend = Join-Path $root "backend"
# The frontend is shared by both services, so it lives at the repository root
# rather than inside "Analyzer Service" alongside this script.
$frontend = Join-Path $repoRoot "frontend"
$venvPython = Join-Path $backend "venv\Scripts\python.exe"
# The tool server is its own service at the repository root, with its own venv.
$mcpDir = Join-Path $repoRoot "analyzerMcpService"
$mcpPython = Join-Path $mcpDir "venv\Scripts\python.exe"

$backendProcess = $null
$mcpProcess = $null

function Stop-Servers {
    if ($script:mcpProcess -and -not $script:mcpProcess.HasExited) {
        Write-Host "Stopping MCP service (PID $($script:mcpProcess.Id))..." -ForegroundColor Yellow
        & taskkill /PID $script:mcpProcess.Id /T /F 2>&1 | Out-Null
    }
    if ($script:backendProcess -and -not $script:backendProcess.HasExited) {
        Write-Host "`nStopping backend (PID $($script:backendProcess.Id))..." -ForegroundColor Yellow
        # Kill the whole tree: uvicorn's reloader is a child, and would
        # otherwise keep port 8000 bound.
        & taskkill /PID $script:backendProcess.Id /T /F 2>&1 | Out-Null
    }
}

try {
    # ---------- checks ----------
    if (-not (Test-Path $backend)) { throw "backend/ not found at $backend" }
    if (-not (Test-Path $mcpDir)) { throw "analyzerMcpService/ not found at $mcpDir" }
    if (-not (Test-Path $frontend)) { throw "frontend/ not found at $frontend (expected at the repository root, beside 'Analyzer Service')" }

    if (-not (Test-Path (Join-Path $backend ".env"))) {
        Write-Host "WARNING: backend\.env not found - copy .env.example and add your API key." -ForegroundColor Yellow
    }

    # ---------- backend deps ----------
    if (-not (Test-Path $venvPython)) {
        Write-Host "Creating Python virtual environment..." -ForegroundColor Cyan
        $py = if (Get-Command py -ErrorAction SilentlyContinue) { "py" } else { "python" }
        if ($py -eq "py") { & py -3.12 -m venv (Join-Path $backend "venv") }
        else { & python -m venv (Join-Path $backend "venv") }
        $Install = $true
    }

    if ($Install) {
        Write-Host "Installing backend dependencies..." -ForegroundColor Cyan
        & $venvPython -m pip install --quiet -r (Join-Path $backend "requirements.txt")
    }

    # ---------- MCP service deps ----------
    if (-not (Test-Path $mcpPython)) {
        Write-Host "Creating MCP service virtual environment..." -ForegroundColor Cyan
        $py = if (Get-Command py -ErrorAction SilentlyContinue) { "py" } else { "python" }
        if ($py -eq "py") { & py -3.12 -m venv (Join-Path $mcpDir "venv") }
        else { & python -m venv (Join-Path $mcpDir "venv") }
        & $mcpPython -m pip install --quiet -r (Join-Path $mcpDir "requirements.txt")
    }
    elseif ($Install) {
        Write-Host "Installing MCP service dependencies..." -ForegroundColor Cyan
        & $mcpPython -m pip install --quiet -r (Join-Path $mcpDir "requirements.txt")
    }
    if (-not (Test-Path (Join-Path $mcpDir ".env"))) {
        Write-Host "WARNING: analyzerMcpService\.env not found - copy .env.example and add your API key." -ForegroundColor Yellow
    }

    # ---------- frontend deps ----------
    if ($Install -or -not (Test-Path (Join-Path $frontend "node_modules"))) {
        Write-Host "Installing frontend dependencies..." -ForegroundColor Cyan
        Push-Location $frontend
        try { & npm install } finally { Pop-Location }
    }

    # ---------- start MCP tool service ----------
    # Before the backend: the backend connects to it during startup (and
    # retries for MCP_CONNECT_TIMEOUT seconds if it is not up yet).
    Write-Host "Starting MCP tool service on http://127.0.0.1:8001 ..." -ForegroundColor Green
    $env:PORT = "8001"
    $mcpProcess = Start-Process -FilePath $mcpPython `
        -ArgumentList "-m", "app.server" `
        -WorkingDirectory $mcpDir `
        -PassThru -NoNewWindow
    $script:mcpProcess = $mcpProcess
    Remove-Item Env:PORT -ErrorAction SilentlyContinue
    $env:MCP_SERVER_URL = "http://127.0.0.1:8001/mcp"

    # ---------- start backend ----------
    Write-Host "Starting backend on http://127.0.0.1:8000 ..." -ForegroundColor Green
    $backendProcess = Start-Process -FilePath $venvPython `
        -ArgumentList "-m", "app.main" `
        -WorkingDirectory $backend `
        -PassThru -NoNewWindow
    $script:backendProcess = $backendProcess

    # Wait for the API to answer before starting the UI, so the first request
    # from the browser can't race backend startup (it waits for the MCP
    # service, so startup takes a few seconds).
    $ready = $false
    foreach ($attempt in 1..60) {
        Start-Sleep -Milliseconds 700
        if ($backendProcess.HasExited) { throw "Backend exited during startup (code $($backendProcess.ExitCode))." }
        try {
            Invoke-RestMethod -Uri "http://127.0.0.1:8000/health" -TimeoutSec 2 | Out-Null
            $ready = $true
            break
        } catch { }
    }
    if ($ready) { Write-Host "Backend is up." -ForegroundColor Green }
    else { Write-Host "Backend did not answer /health yet - continuing anyway." -ForegroundColor Yellow }

    # ---------- start frontend (foreground) ----------
    Write-Host "Starting frontend on http://localhost:5173 ..." -ForegroundColor Green
    Write-Host "Note: the 'Add lab report' page also needs patientService on :8082, which this script does not start." -ForegroundColor DarkGray
    Write-Host "Press Ctrl+C to stop all servers.`n" -ForegroundColor Cyan
    Push-Location $frontend
    try { & npm run dev } finally { Pop-Location }
}
finally {
    Stop-Servers
}
