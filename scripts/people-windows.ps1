# Windows developer launcher. Never opens or migrates the production index.
[CmdletBinding()]
param([string]$Python = "", [string]$GitBash = "", [string]$MsysRoot = "C:\msys64",
      [switch]$RuntimeOnly, [switch]$NoLaunch)
$ErrorActionPreference = "Stop"
if ($env:OS -ne "Windows_NT") { throw "Windows is required." }
Set-Location (Split-Path $PSScriptRoot -Parent)
$root = (Get-Location).Path
$dev = Join-Path $root ".dev"
$index = Join-Path $dev "people-windows-index"
$models = Join-Path $dev "models"
$settings = Join-Path $dev "people-windows-settings.json"
$venv = Join-Path $dev "people-windows-venv"
function Check-Exit($step) { if ($LASTEXITCODE -ne 0) { throw "$step failed (exit $LASTEXITCODE)" } }
New-Item -ItemType Directory -Force $index,$models | Out-Null
if ($Python) {
    & $Python -c 'import sys; assert (3,11) <= sys.version_info[:2] <= (3,12)'
    Check-Exit "Python version check"
    & $Python -m venv $venv
} else {
    if (-not (Get-Command py -ErrorAction SilentlyContinue)) { throw "Install Python 3.12 from python.org (with the py launcher), or pass -Python <path>." }
    & py -3.12 -m venv $venv
}
Check-Exit "Create venv"
$runtime = Join-Path $venv "Scripts\python.exe"
& $runtime -m pip install --disable-pip-version-check --only-binary=:all: -r scripts/people/requirements.txt
Check-Exit "Install People dependencies"
& $runtime scripts/people/setup.py $index
Check-Exit "Verify/download People models"
& $runtime -m unittest discover -s scripts/people -p "test_*.py"
Check-Exit "People worker tests"
if ($RuntimeOnly) { Write-Host "Runtime prepared in $index; no biometric processing enabled."; return }
foreach ($command in @("git","swift","cmake","ninja","cargo","node","npx","cl")) {
    if (-not (Get-Command $command -ErrorAction SilentlyContinue)) { throw "Missing $command. Install the documented prerequisites and use x64 Native Tools Command Prompt/Developer PowerShell for VS." }
}
if (-not $env:VCToolsRedistDir) { throw "Start from an x64 Visual Studio developer environment (VCToolsRedistDir missing)." }
if (-not $GitBash) {
    $git = (Get-Command git).Source
    $GitBash = Join-Path (Split-Path (Split-Path $git -Parent) -Parent) "bin\bash.exe"
}
if (-not (Test-Path $GitBash)) { throw "Pass -GitBash with Git for Windows bash.exe." }
if (-not (Test-Path "Vendor/ffmpeg/bin/ffmpeg.exe")) {
    $msys = Join-Path $MsysRoot "msys2_shell.cmd"
    if (-not (Test-Path $msys)) { throw "Install MSYS2 with MINGW64 dependencies or build ffmpeg using scripts/build-ffmpeg.sh." }
    & $msys -defterm -no-start -mingw64 -here -c "bash scripts/build-ffmpeg.sh"
    Check-Exit "Build ffmpeg"
}
& $GitBash -c 'bash scripts/fetch-vendor.sh && bash scripts/build-llama.sh && bash scripts/package-windows.sh'
Check-Exit "Build Windows shell and helper"
if ($NoLaunch) { return }
$exe = Join-Path $root "shell\src-tauri\target\release\digup-shell.exe"
$helper = Join-Path $root "shell\src-tauri\helper\digup.exe"
if (-not (Test-Path $exe) -or -not (Test-Path $helper)) { throw "Build outputs not found; inspect build logs." }
& $exe --helper $helper --index $index --models $models --settings $settings
