param([string]$Proxy = '')
$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath $PSScriptRoot
. "$PSScriptRoot/windows-docker.ps1"
try {
    if (!(Get-Command docker -ErrorAction SilentlyContinue)) {
        Write-Host '[1/3] Installing Docker Desktop online using Windows Package Manager...'
        & winget install --exact --id Docker.DockerDesktop --source winget
        if ($LASTEXITCODE) { throw 'Docker Desktop installation failed or requires a restart.' }
        Write-Host 'Start Docker Desktop, finish its initial setup, then run this command again.'
        exit 0
    }
    Write-Host '[1/3] Checking Docker Desktop (Linux containers)...'
    Wait-WhaleDocker
    $manifest = Get-Content -LiteralPath bundle.json -Raw -Encoding UTF8 | ConvertFrom-Json
    Write-Host '[2/3] Verifying bundled source files...'
    foreach ($file in $manifest.files) {
        $path = Join-Path $PSScriptRoot $file.path
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -ne $file.sha256) {
            throw "Package checksum mismatch: $($file.path)"
        }
    }
    Write-Host '[3/3] Downloading dependencies and building the application; progress follows...'
    $buildArgs = @('build', '--progress', 'plain', '--file', 'source/Dockerfile', '--tag', $manifest.image)
    if ($Proxy) {
        $uri = [UriBuilder]$Proxy
        if ($uri.Host -in @('127.0.0.1', 'localhost', '::1')) { $uri.Host = 'host.docker.internal' }
        $buildArgs += @('--build-arg', "HTTP_PROXY=$($uri.Uri.AbsoluteUri)", '--build-arg', "HTTPS_PROXY=$($uri.Uri.AbsoluteUri)")
    }
    & docker @buildArgs source
    if ($LASTEXITCODE) { throw 'Online image build failed. Fix the reported network or download error and retry.' }
    Write-Host 'Installation finished. Run windows-start.cmd.'
} catch {
    Write-Host "Installation failed: $_" -ForegroundColor Red
    exit 1
}
