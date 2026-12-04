[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $OutputPath
)

$ErrorActionPreference = 'Stop'

$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$vsPath = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if ($LASTEXITCODE -ne 0 -or -not $vsPath) {
    throw 'Visual Studio C++ x64 build tools are required on the GitHub runner.'
}

$developerShell = Join-Path $vsPath 'Common7\Tools\Launch-VsDevShell.ps1'
& $developerShell -Arch amd64 -HostArch amd64 -SkipAutomaticLocation

$output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
$source = Join-Path $PSScriptRoot 'MoonTVPlus.cpp'
$objectPath = Join-Path ([IO.Path]::GetTempPath()) ("MoonTVPlus-{0}.obj" -f [guid]::NewGuid().ToString('N'))
try {
    & cl.exe /nologo /std:c++17 /EHsc /O2 /MT /W4 "/Fo:$objectPath" "/Fe:$output" $source /link Shell32.lib Ole32.lib
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to build MoonTVPlus.exe (exit code $LASTEXITCODE)."
    }
} finally {
    if (Test-Path -LiteralPath $objectPath) {
        Remove-Item -LiteralPath $objectPath
    }
}
