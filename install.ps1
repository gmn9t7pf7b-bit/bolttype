# BoltType für Windows installieren oder aktualisieren (ohne Administratorrechte). In PowerShell:
#   irm https://raw.githubusercontent.com/gmn9t7pf7b-bit/bolttype/main/install.ps1 | iex
# Lädt die aktuelle Version, prüft SHA-256, installiert für dein Benutzerkonto und startet BoltType.
& {
  $ErrorActionPreference = 'Stop'
  $ProgressPreference = 'SilentlyContinue'   # sonst ist der Download in PowerShell 5 sehr langsam
  [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
  $base = 'https://github.com/gmn9t7pf7b-bit/bolttype/releases/latest/download'
  $name = 'BoltType-Windows-Setup.exe'
  $dir = Join-Path ([IO.Path]::GetTempPath()) ('bolttype-' + [Guid]::NewGuid())
  New-Item -ItemType Directory $dir | Out-Null
  try {
    Write-Host 'Lade BoltType (etwa 85 MB) ...'
    $setup = Join-Path $dir $name
    $sums = Join-Path $dir 'SHA256SUMS.txt'
    Invoke-WebRequest -UseBasicParsing "$base/$name" -OutFile $setup
    Invoke-WebRequest -UseBasicParsing "$base/SHA256SUMS.txt" -OutFile $sums
    $want = Get-Content $sums | ForEach-Object { $p = $_ -split '\s+'; if ($p[1] -eq $name) { $p[0] } }
    $have = (Get-FileHash $setup -Algorithm SHA256).Hash
    if (-not $want -or $want -ne $have) { throw 'Pruefsumme stimmt nicht - abgebrochen.' }
    Write-Host 'Installiere ...'
    $p = Start-Process $setup -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART' -PassThru -Wait
    if ($p.ExitCode -ne 0) { throw "Installation fehlgeschlagen (Code $($p.ExitCode))." }
    $exe = Join-Path $env:LOCALAPPDATA 'Programs\BoltType\BoltType.exe'
    if (-not $env:BOLTTYPE_NO_START) { Start-Process $exe }
    Write-Host 'Fertig - BoltType laeuft. Du findest es im Startmenue.'
  } finally { Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue }
}
