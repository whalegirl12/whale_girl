param([ValidateRange(1,65535)][int]$Port = 8788)
$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath $PSScriptRoot
. "$PSScriptRoot/windows-docker.ps1"
function Invoke-Docker {
    & docker @args
    if ($LASTEXITCODE -ne 0) { throw "Docker failed ($LASTEXITCODE): $($args[0])" }
}
try {
    Write-Host '[1/5] Checking Docker Desktop (Linux containers)...'
    Wait-WhaleDocker
    Invoke-Docker compose version
    $manifest = Get-Content -LiteralPath bundle.json -Raw -Encoding UTF8 | ConvertFrom-Json
    Write-Host '[2/5] Checking installed application image...'
    & docker image inspect $manifest.image *> $null
    if ($LASTEXITCODE) { throw 'Run windows-install.cmd first to download and build the application.' }
    $env:WHALE_IMAGE = $manifest.image
    $env:WHALE_CONSOLE_PORT = "$Port"
    Write-Host '[3/5] Starting services; waiting for health check (up to 240 seconds)...'
    Invoke-Docker compose up -d --no-build --pull never --wait --wait-timeout 240
    Invoke-Docker compose ps
    Write-Host '[4/5] Requesting a fresh console pairing key...'
    $pair = (Invoke-Docker compose exec -T --user 1000 whale-girl whale-linux pairing | Out-String) | ConvertFrom-Json
    if (!$pair.ok -or !$pair.result.pairingKey) { throw 'Runtime did not return a pairing key.' }
    Write-Host "Console: http://127.0.0.1:$Port/"
    Write-Host "Pairing key: $($pair.result.pairingKey)"
    Write-Host 'This key replaces the previous key. Do not share it.'
    Write-Host '[5/5] Ready. Phone approval may still be required by WeChat.'
} catch {
    Write-Host "Startup failed: $_" -ForegroundColor Red
    Write-Host 'Check Docker Desktop, port availability, and docker compose logs --tail 60.'
    exit 1
}
