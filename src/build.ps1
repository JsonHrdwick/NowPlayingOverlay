# build.ps1 - compiles NowPlayingReader.cs into NowPlayingReader.dll
#
# Uses the .NET Framework compiler plus the Windows SDK's WinRT metadata.
# Add-Type can't do this itself: it tries to load Windows.winmd as a normal
# assembly and fails, so csc.exe has to be driven directly.

$ErrorActionPreference = 'Stop'
$dir = Split-Path -Parent $MyInvocation.MyCommand.Path

$csc = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { throw "C# compiler not found at $csc" }

# Newest installed Windows SDK metadata.
$winmd = Get-ChildItem 'C:\Program Files (x86)\Windows Kits\10\UnionMetadata' -Directory -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match '^\d+\.' } |
    Sort-Object { [version]$_.Name } -Descending |
    ForEach-Object { Join-Path $_.FullName 'Windows.winmd' } |
    Where-Object { Test-Path $_ } |
    Select-Object -First 1
if (-not $winmd) { throw 'Windows.winmd not found - the Windows 10/11 SDK is required.' }

# .NET Framework facades, needed because Windows.winmd references System.Runtime.
$facades = Get-ChildItem 'C:\Program Files (x86)\Reference Assemblies\Microsoft\Framework\.NETFramework' -Directory -ErrorAction SilentlyContinue |
    Sort-Object Name -Descending |
    ForEach-Object { Join-Path $_.FullName 'Facades' } |
    Where-Object { Test-Path $_ } |
    Select-Object -First 1
if (-not $facades) { throw '.NET Framework reference facades not found.' }

$wrt = Get-ChildItem (Join-Path $env:SystemRoot 'Microsoft.Net\assembly\GAC_MSIL\System.Runtime.WindowsRuntime') `
    -Recurse -Filter 'System.Runtime.WindowsRuntime.dll' | Select-Object -First 1 -ExpandProperty FullName

Write-Host "winmd   : $winmd"
Write-Host "facades : $facades"

& $csc /nologo /target:library /out:"$dir\NowPlayingReader.dll" `
    /reference:"$winmd" `
    /reference:"$wrt" `
    /reference:"$facades\System.Runtime.dll" `
    /reference:"$facades\System.Runtime.InteropServices.WindowsRuntime.dll" `
    /reference:"$facades\System.IO.dll" `
    /reference:"$facades\System.Threading.Tasks.dll" `
    "$dir\NowPlayingReader.cs"

if ($LASTEXITCODE -ne 0) { throw "Compilation failed (exit $LASTEXITCODE)." }
Write-Host "Built: $dir\NowPlayingReader.dll" -ForegroundColor Green
