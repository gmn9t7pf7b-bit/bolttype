# Baut BoltType für Windows: Tests, App (eine .exe, .NET eingebaut), MCP-Brücke (nativ), Installer.
#   pwsh windows/scripts/build.ps1            → publish\ + dist\BoltType-<Version>-Windows-Setup.exe (wenn Inno Setup da ist)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$version = '1.3.0'

dotnet test tests/BoltType.Core.Tests -c Release
if ($LASTEXITCODE) { throw 'Tests fehlgeschlagen' }

Remove-Item -Recurse -Force publish -ErrorAction SilentlyContinue
dotnet publish src/BoltType -c Release -r win-x64 --self-contained true `
  -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:EnableCompressionInSingleFile=true `
  -p:DebugType=none -o publish
if ($LASTEXITCODE) { throw 'Publish App fehlgeschlagen' }
dotnet publish src/bolttype-mcp -c Release -r win-x64 -p:DebugType=none -o publish/mcp
if ($LASTEXITCODE) { throw 'Publish MCP fehlgeschlagen' }
Copy-Item publish/mcp/bolttype-mcp.exe publish/bolttype-mcp.exe -Force
Remove-Item -Recurse -Force publish/mcp

$iscc = @("${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe", "$env:ProgramFiles\Inno Setup 6\ISCC.exe", "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe") |
  Where-Object { Test-Path $_ } | Select-Object -First 1
if ($iscc) {
  & $iscc "/DAppVersion=$version" "/DPublishDir=..\publish" installer\bolttype.iss
  if ($LASTEXITCODE) { throw 'Installer fehlgeschlagen' }
  Get-FileHash dist\*.exe -Algorithm SHA256 | ForEach-Object { "$($_.Hash.ToLower())  $(Split-Path -Leaf $_.Path)" } | Set-Content dist\SHA256SUMS.txt
} else {
  Write-Warning 'Inno Setup 6 nicht gefunden – nur publish\ gebaut (winget install JRSoftware.InnoSetup).'
}
