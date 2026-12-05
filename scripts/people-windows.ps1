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
# Probe the actual interpreter, not just the presence of py.exe. The launcher
# can retain a registered path to a Python installation that no longer exists.
function Resolve-Python([string]$Executable, [string[]]$LauncherArgs = @()) {
    $ErrorActionPreference = "Continue"
    try {
        $probe = & $Executable @LauncherArgs -c 'import sys, platform, venv; assert (3,11) <= sys.version_info[:2] <= (3,12) and platform.machine().lower() in ("amd64","x86_64"); print(sys.executable)' 2>$null
        if ($LASTEXITCODE -eq 0 -and $probe) {
            $candidate = [string]($probe | Select-Object -Last 1)
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
        }
    } catch { }
    return $null
}

$basePython = $null
if ($Python) {
    $basePython = Resolve-Python $Python
    if (-not $basePython) { throw "The -Python interpreter is not usable. Supply an existing 64-bit Python 3.11 or 3.12 executable." }
} else {
    $launcher = Get-Command py.exe -ErrorAction SilentlyContinue
    if ($launcher) {
        $basePython = Resolve-Python $launcher.Source @("-3.12")
        if (-not $basePython) { $basePython = Resolve-Python $launcher.Source @("-3.11") }
    }
    if (-not $basePython) {
        foreach ($command in @(Get-Command python.exe,python3.12.exe,python3.11.exe,python3.exe -All -ErrorAction SilentlyContinue)) {
            if ($command.Source -like "*\Microsoft\WindowsApps\*") { continue }
            $basePython = Resolve-Python $command.Source
            if ($basePython) { break }
        }
    }
    if (-not $basePython) {
        foreach ($directory in @($env:LOCALAPPDATA, $env:ProgramFiles)) {
            if (-not $directory) { continue }
            foreach ($relative in @("Programs\Python\Python312\python.exe", "Programs\Python\Python311\python.exe", "Python312\python.exe", "Python311\python.exe")) {
                $candidate = Join-Path $directory $relative
                if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) { continue }
                $basePython = Resolve-Python $candidate
                if ($basePython) { break }
            }
            if ($basePython) { break }
        }
    }
    if (-not $basePython) {
        throw "No working x64 Python 3.11/3.12 found. The py launcher may point to a missing interpreter. Install Python 3.12 from python.org, or rerun with -Python <full path to python.exe>. Inspect registrations with py -0p and PATH with where.exe python."
    }
}
Write-Host "Using Python: $basePython"
& $basePython -m venv $venv
Check-Exit "Create venv"
$runtime = Join-Path $venv "Scripts\python.exe"
if (-not (Resolve-Python $runtime)) {
    throw "The project virtual environment is not usable. Delete only .dev\people-windows-venv and rerun the script."
}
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
