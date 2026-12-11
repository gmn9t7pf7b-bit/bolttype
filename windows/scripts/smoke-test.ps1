# End-to-end check on a real Windows machine/runner: starts Riffex.exe, waits for its MCP server,
# then talks to it through riffex-mcp.exe exactly like Claude Code does (initialize + tools/list + ping).
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$pub = Join-Path $root 'publish'
$data = Join-Path ([IO.Path]::GetTempPath()) ("riffex-smoke-" + [Guid]::NewGuid())
New-Item -ItemType Directory $data | Out-Null
$env:RIFFEX_DATA_DIR = $data

$app = Start-Process (Join-Path $pub 'Riffex.exe') -ArgumentList '--background' -PassThru
try {
  $cfg = Join-Path $data 'mcp.json'
  for ($i = 0; $i -lt 60 -and -not (Test-Path $cfg); $i++) { Start-Sleep -Milliseconds 500 }
  if (-not (Test-Path $cfg)) { throw 'Riffex hat keinen MCP-Server gestartet (mcp.json fehlt)' }
  if ($app.HasExited) { throw "Riffex ist beendet (Exit $($app.ExitCode))" }

  $lines = @(
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"smoke","version":"1"}}}',
    '{"jsonrpc":"2.0","method":"notifications/initialized"}',
    '{"jsonrpc":"2.0","id":2,"method":"tools/list"}',
    '{"jsonrpc":"2.0","id":3,"method":"ping"}'
  )
  $out = ($lines -join "`n") | & (Join-Path $pub 'riffex-mcp.exe')
  $out | ForEach-Object { Write-Host $_ }
  $json = $out | ForEach-Object { $_ | ConvertFrom-Json }
  if (($json | Where-Object id -eq 1).result.serverInfo.name -ne 'riffex') { throw 'initialize fehlgeschlagen' }
  if (($json | Where-Object id -eq 2).result.tools[0].name -ne 'ask_user_dictation') { throw 'tools/list fehlgeschlagen' }
  if (-not ($json | Where-Object id -eq 3).result) { throw 'ping fehlgeschlagen' }

  # Without the token the server must refuse.
  $port = (Get-Content $cfg | ConvertFrom-Json).port
  $r = Invoke-WebRequest -UseBasicParsing -SkipHttpErrorCheck -Method Post -Uri "http://127.0.0.1:$port/mcp" `
    -Body '{"jsonrpc":"2.0","id":1,"method":"ping"}' -ContentType 'application/json'
  if ($r.StatusCode -ne 401) { throw "Ohne Token erwartet 401, bekommen: $($r.StatusCode)" }
  Write-Host 'SMOKE TEST OK'
} finally {
  if (-not $app.HasExited) { Stop-Process -Id $app.Id -Force }
  Remove-Item -Recurse -Force $data -ErrorAction SilentlyContinue
}
