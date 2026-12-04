#Requires -Version 7.0
param(
    [Parameter(Mandatory)]
    [string] $OutputDirectory
)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../..')).Path
$version = (Get-Content -LiteralPath (Join-Path $repo 'VERSION.txt') -Raw).Trim()
if ($version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+(?:[-+][a-zA-Z0-9.+-]+)?$') {
    throw 'VERSION.txt does not contain a valid package version.'
}

$output = (New-Item -ItemType Directory -Path $OutputDirectory -Force).FullName
$archivePath = Join-Path $output "MoonTVPlus-$version-win-x64.zip"
if (Test-Path -LiteralPath $archivePath) {
    throw "Archive already exists: $archivePath"
}

$stage = (New-Item -ItemType Directory -Path (Join-Path $output "moontv-stage-$([guid]::NewGuid().ToString('N'))")).FullName
$appPath = (New-Item -ItemType Directory -Path (Join-Path $stage 'app')).FullName
$runtimePath = (New-Item -ItemType Directory -Path (Join-Path $stage 'runtime')).FullName
$appScripts = (New-Item -ItemType Directory -Path (Join-Path $appPath 'scripts')).FullName
$appLib = (New-Item -ItemType Directory -Path (Join-Path $appPath 'src/lib') -Force).FullName

$standaloneBuild = Join-Path $repo '.next/standalone/.next'
if (!(Test-Path -LiteralPath (Join-Path $standaloneBuild 'BUILD_ID') -PathType Leaf)) {
    throw 'The Next.js standalone build is missing.'
}

# Reuse the compiled server output and the same custom server files as Docker.
# A hoisted production install supplies physical dependencies that survive ZIP extraction.
Copy-Item -LiteralPath $standaloneBuild -Destination $appPath -Recurse
Copy-Item -LiteralPath (Join-Path $repo '.next/static') -Destination (Join-Path $appPath '.next') -Recurse
foreach ($directory in 'public', 'migrations') {
    Copy-Item -LiteralPath (Join-Path $repo $directory) -Destination $appPath -Recurse
}
foreach ($file in 'package.json', 'pnpm-lock.yaml', 'pnpm-workspace.yaml', 'server.js', 'start.js') {
    Copy-Item -LiteralPath (Join-Path $repo $file) -Destination $appPath
}
foreach ($file in 'generate-manifest.js', 'init-sqlite.js') {
    Copy-Item -LiteralPath (Join-Path $repo "scripts/$file") -Destination $appScripts
}
Copy-Item -LiteralPath (Join-Path $repo 'src/lib/tv-remote-hub.js') -Destination $appLib
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'start.cjs') -Destination (Join-Path $appPath 'windows-start.cjs')
Copy-Item -LiteralPath (Join-Path $repo 'LICENSE') -Destination $stage
Copy-Item -LiteralPath (Join-Path $repo 'VERSION.txt') -Destination $stage
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'README.txt') -Destination $stage

pnpm --dir $appPath install --prod --frozen-lockfile --config.node-linker=hoisted --reporter=append-only | Out-Host
if ($LASTEXITCODE -ne 0) { throw "Production dependency install exited with code $LASTEXITCODE." }

# Bundle the Node.js distribution that installed the native modules on this runner.
$nodeInfo = node -p 'JSON.stringify({ path: process.execPath, version: process.version, arch: process.arch })' | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $nodeInfo.arch -ne 'x64' -or $nodeInfo.version -notmatch '^v24\.\d+\.\d+$') {
    throw 'Expected Node.js 24 x64 to package the Windows runtime.'
}
Copy-Item -LiteralPath $nodeInfo.path -Destination (Join-Path $runtimePath 'node.exe')
$nodeLicense = Join-Path (Split-Path -Parent $nodeInfo.path) 'LICENSE'
$licenseDestination = Join-Path $runtimePath 'LICENSE'
if (Test-Path -LiteralPath $nodeLicense -PathType Leaf) {
    Copy-Item -LiteralPath $nodeLicense -Destination $licenseDestination
} else {
    # The runner may provide the executable without the distribution's license file.
    Invoke-WebRequest -Uri "https://raw.githubusercontent.com/nodejs/node/$($nodeInfo.version)/LICENSE" `
        -OutFile $licenseDestination -TimeoutSec 30 -MaximumRetryCount 2
}
& (Join-Path $PSScriptRoot 'launcher/build.ps1') -OutputPath (Join-Path $stage 'MoonTVPlus.exe') | Out-Host

$firstLink = Get-ChildItem -LiteralPath $stage -Force -Recurse -Attributes ReparsePoint | Select-Object -First 1
if ($firstLink) {
    throw "The portable package contains a link: $($firstLink.FullName)"
}

[System.IO.Compression.ZipFile]::CreateFromDirectory($stage, $archivePath, 'Optimal', $false)
$archivePath
