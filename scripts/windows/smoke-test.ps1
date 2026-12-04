#Requires -Version 7.0
param(
    [Parameter(Mandatory)]
    [string] $ArchivePath
)

$ErrorActionPreference = 'Stop'
$testRoot = (New-Item -ItemType Directory -Path (Join-Path ([System.IO.Path]::GetTempPath()) "moontv-test-$([guid]::NewGuid().ToString('N'))")).FullName
# Simulate extracting the package under a Next.js source checkout.
Set-Content -LiteralPath (Join-Path $testRoot 'next.config.js') -Value "throw new Error('The portable app loaded a parent next.config.js');" -Encoding utf8
$installPath = Join-Path $testRoot 'out/MoonTVPlus 便携版'
[System.IO.Compression.ZipFile]::ExtractToDirectory($ArchivePath, $installPath)
$launcherPath = Join-Path $installPath 'MoonTVPlus.exe'
$nodePath = Join-Path $installPath 'runtime/node.exe'
$settingsPath = Join-Path $installPath 'data/settings.json'
$dbPath = Join-Path $installPath 'data/moontv.db'

Push-Location -LiteralPath (Join-Path $installPath 'app')
try {
    & $nodePath -e "const db = require('better-sqlite3')(':memory:'); if (db.prepare('SELECT 1 AS ok').get().ok !== 1) process.exit(1); db.close(); require('sharp');"
    if ($LASTEXITCODE -ne 0) { throw 'The bundled Node.js could not load its native dependencies.' }
} finally {
    Pop-Location
}

$reservation = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
$reservation.Start()
$env:PORT = $reservation.LocalEndpoint.Port.ToString()
$reservation.Stop()
$env:MOONTV_WINDOWS_NO_BROWSER = '1'
$baseUrl = "http://127.0.0.1:$env:PORT"
$credentials = $null

foreach ($attempt in 1, 2) {
    $stdout = Join-Path $testRoot "stdout-$attempt.log"
    $stderr = Join-Path $testRoot "stderr-$attempt.log"
    $launcher = Start-Process -FilePath $launcherPath -WorkingDirectory $testRoot -PassThru -NoNewWindow `
        -RedirectStandardOutput $stdout -RedirectStandardError $stderr
    try {
        $loginPage = $null
        $until = [DateTime]::UtcNow.AddSeconds(90)
        while ([DateTime]::UtcNow -lt $until) {
            if ($launcher.HasExited) { throw "MoonTVPlus.exe exited with code $($launcher.ExitCode)." }
            try {
                $loginPage = Invoke-WebRequest -Uri "$baseUrl/login" -NoProxy -TimeoutSec 3
                break
            } catch {
                Start-Sleep -Milliseconds 500
            }
        }
        if (!$loginPage -or $loginPage.StatusCode -ne 200) { throw 'The login page did not become available.' }

        $listener = @(Get-NetTCPConnection -LocalPort ([int]$env:PORT) -State Listen)
        if ($listener.Count -ne 1 -or $listener[0].LocalAddress -ne '127.0.0.1') {
            throw 'The packaged server is not listening exclusively on the loopback interface.'
        }
        if ((Get-Process -Id $listener[0].OwningProcess).Path -ne $nodePath) {
            throw 'The request was served by a process other than the bundled Node.js.'
        }

        $staticPath = [regex]::Match($loginPage.Content, '/_next/static/[^"\s<>]+\.js').Value
        if (!$staticPath) { throw 'The login page did not reference a Next.js JavaScript asset.' }
        $scriptResponse = Invoke-WebRequest -Uri "$baseUrl$staticPath" -NoProxy -TimeoutSec 10
        if ($scriptResponse.StatusCode -ne 200 -or $scriptResponse.Content.Length -eq 0) { throw 'The JavaScript asset is missing.' }
        $icon = Invoke-WebRequest -Uri "$baseUrl/icons/icon-192x192.png" -NoProxy -TimeoutSec 10
        if ($icon.StatusCode -ne 200 -or $icon.Content.Length -eq 0) { throw 'The public icon is missing.' }

        $serverConfig = Invoke-RestMethod -Uri "$baseUrl/api/server-config" -NoProxy -TimeoutSec 10
        if ($serverConfig.StorageType -ne 'd1' -or !(Test-Path -LiteralPath $dbPath -PathType Leaf)) {
            throw 'The packaged app did not initialize its persistent SQLite database.'
        }
        $socket = Invoke-WebRequest -Uri "$baseUrl/socket.io/?EIO=4&transport=polling" -NoProxy -TimeoutSec 10
        if ($socket.Content -notmatch '^0\{.*"sid":') { throw 'The custom Socket.IO server did not respond.' }

        $settings = Get-Content -LiteralPath $settingsPath -Raw | ConvertFrom-Json
        if (!$settings.username -or $settings.password.Length -lt 16) { throw 'The first run did not create a sufficiently long password.' }
        if ($credentials -and ($credentials.username -cne $settings.username -or $credentials.password -cne $settings.password)) {
            throw 'Settings changed after restart.'
        }
        $credentials = @{ username = $settings.username; password = $settings.password }
        $login = Invoke-RestMethod -Uri "$baseUrl/api/login" -Method Post -NoProxy -TimeoutSec 10 `
            -ContentType 'application/json' -Body ($credentials | ConvertTo-Json -Compress) -SessionVariable smokeSession
        if (!$login.ok -or $login.auth.role -ne 'owner') { throw 'The generated account could not sign in as owner.' }
        $admin = Invoke-RestMethod -Uri "$baseUrl/api/admin/config" -WebSession $smokeSession -NoProxy -TimeoutSec 10
        if ($admin.Role -ne 'owner' -or !$admin.Config) { throw 'The signed-in owner could not load the admin configuration.' }
        if (!(Select-String -LiteralPath $stdout -SimpleMatch "MoonTVPlus is ready at $baseUrl" -Quiet)) {
            throw 'The launcher did not recognize the application readiness marker.'
        }
        Write-Host "Windows portable startup $attempt passed."
    } catch {
        # The first-run console may contain the generated password. Print the error stream only.
        Get-Content -LiteralPath $stderr -Tail 35
        throw
    } finally {
        if (!$launcher.HasExited) {
            $launcher.Kill($true)
            $launcher.WaitForExit()
        }
        $launcher.Dispose()
    }
}
