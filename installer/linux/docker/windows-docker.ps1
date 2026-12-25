function Wait-WhaleDocker {
    $desktopPaths = @(
        (Join-Path $env:LOCALAPPDATA 'Programs/DockerDesktop/Docker Desktop.exe'),
        (Join-Path $env:ProgramFiles 'Docker/Docker/Docker Desktop.exe')
    )
    foreach ($desktop in $desktopPaths) {
        $bin = Join-Path (Split-Path $desktop) 'resources/bin'
        if (!(Get-Command docker -ErrorAction SilentlyContinue) -and (Test-Path (Join-Path $bin 'docker.exe'))) {
            $env:PATH = "$bin;$env:PATH"
        }
    }
    if (!(Get-Command docker -ErrorAction SilentlyContinue)) { throw 'Run windows-install.cmd to install Docker Desktop.' }
    $os = & docker info --format '{{.OSType}}' 2>$null
    if ($LASTEXITCODE -eq 0) {
        if ($os -ne 'linux') { throw 'Switch Docker Desktop to Linux containers.' }
        return
    }
    $desktop = $desktopPaths | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if (!$desktop) { throw 'Docker engine is unavailable. Start Docker Desktop and retry.' }
    Write-Host 'Starting Docker Desktop; waiting up to 180 seconds...'
    Start-Process -FilePath $desktop -WindowStyle Hidden
    for ($attempt = 0; $attempt -lt 90; $attempt++) {
        Start-Sleep -Seconds 2
        $os = & docker info --format '{{.OSType}}' 2>$null
        if ($LASTEXITCODE -eq 0) {
            if ($os -ne 'linux') { throw 'Switch Docker Desktop to Linux containers.' }
            return
        }
        Write-Progress -Activity 'Starting Docker Desktop' -Status 'Waiting for Linux engine' -PercentComplete ($attempt*100/90)
    }
    throw 'Docker did not become ready. Complete its initial setup and retry.'
}
