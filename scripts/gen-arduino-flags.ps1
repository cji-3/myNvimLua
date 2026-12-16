# gen-arduino-flags.ps1
# Generate compile_flags.txt from scratch for a classic Arduino (AVR / Uno)
# sketch, so clangd in Neovim can find Arduino.h and library headers.
#
# Usage:
#   .\gen-arduino-flags.ps1                     # write to current folder
#   .\gen-arduino-flags.ps1 -OutputDir "C:\path\to\sketch"
#
# If PowerShell blocks the script:
#   powershell -ExecutionPolicy Bypass -File .\gen-arduino-flags.ps1
#
# Note: comments are ASCII on purpose (Windows PowerShell 5.1 encoding).

param(
    [string]$OutputDir = (Get-Location).Path
)

# ===================== Config (empty = auto-detect) =====================
$UserName = ""                 # empty = $env:USERNAME
$DocumentsPath = ""            # empty = [Environment]::GetFolderPath("MyDocuments")
$ArduinoLibrariesPath = ""     # empty = <Documents>\Arduino\libraries
$ArduinoIdePath = ""           # empty = search common install locations
$BoardDefine = "ARDUINO_AVR_UNO"
$CpuDefine = "__AVR_ATmega328P__"
$FCpu = "16000000L"
$CppStandard = "gnu++11"
$ArduinoIdeVersion = "10819"
$ExtraDefines = @()
$ExtraIncludeDirs = @()
# ========================================================================

if (-not $UserName) { $UserName = $env:USERNAME }
if (-not $DocumentsPath) { $DocumentsPath = [Environment]::GetFolderPath("MyDocuments") }
if (-not $ArduinoLibrariesPath) {
    if (Test-Path "D:\libraries\Documents\Arduino\libraries") {
        $ArduinoLibrariesPath = "D:\libraries\Documents\Arduino\libraries"
    } else {
        $ArduinoLibrariesPath = Join-Path $DocumentsPath "Arduino\libraries"
    }
}

if (-not $ArduinoIdePath) {
    $candidates = @(
        "C:\Program Files\arduino-1.8.19",
        "C:\Program Files (x86)\Arduino",
        "C:\Program Files\Arduino"
    )
    foreach ($c in $candidates) {
        if (Test-Path (Join-Path $c "hardware\arduino\avr")) { $ArduinoIdePath = $c; break }
    }
}
if (-not $ArduinoIdePath) {
    Write-Host "ERROR: Arduino IDE (AVR core) not found. Set `$ArduinoIdePath at the top of this script."
    exit 1
}

$avrCore = Join-Path $ArduinoIdePath "hardware\arduino\avr"
$avrToolsInclude = Join-Path $ArduinoIdePath "hardware\tools\avr\avr\include"

$includeDirs = New-Object System.Collections.Generic.List[string]
$seen = New-Object System.Collections.Generic.HashSet[string]

function Add-IncludeDir([string]$dir) {
    if (-not $dir) { return }
    if (-not (Test-Path $dir)) {
        Write-Host "WARN: skip missing dir: $dir"
        return
    }
    $full = (Resolve-Path $dir).Path
    if ($seen.Add($full.ToLower())) {
        $includeDirs.Add($full.Replace("\", "/"))
    }
}

function Add-IncludeTree([string]$root) {
    if (-not (Test-Path $root)) {
        Write-Host "WARN: skip missing dir: $root"
        return
    }
    Add-IncludeDir $root
    Get-ChildItem -Path $root -Directory -Recurse -ErrorAction SilentlyContinue |
        ForEach-Object { Add-IncludeDir $_.FullName }
}

# Core, variant, toolchain headers: single dirs.
Add-IncludeDir (Join-Path $avrCore "cores\arduino")
Add-IncludeDir (Join-Path $avrCore "variants\standard")
Add-IncludeDir $avrToolsInclude
Add-IncludeTree (Join-Path $ArduinoIdePath "libraries")

# Library trees: expand recursively, clangd -I is not recursive.
Add-IncludeTree (Join-Path $avrCore "libraries")
Add-IncludeTree $ArduinoLibrariesPath
foreach ($d in $ExtraIncludeDirs) { Add-IncludeTree $d }

$lines = New-Object System.Collections.Generic.List[string]
$lines.Add("-xc++")
$lines.Add("-std=$CppStandard")
$lines.Add("-DARDUINO=$ArduinoIdeVersion")
$lines.Add("-D$BoardDefine")
$lines.Add("-DARDUINO_ARCH_AVR")
$lines.Add("-D$CpuDefine")
$lines.Add("-DF_CPU=$FCpu")
foreach ($d in $ExtraDefines) { $lines.Add("-D$d") }
$lines.Add("-I.")
foreach ($dir in $includeDirs) { $lines.Add("-I$dir") }

if (-not (Test-Path $OutputDir)) {
    New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
}
$outFile = Join-Path $OutputDir "compile_flags.txt"
$lines | Set-Content -Path $outFile -Encoding ASCII

Write-Host "User:        $UserName"
Write-Host "Documents:   $DocumentsPath"
Write-Host "Arduino IDE: $ArduinoIdePath"
Write-Host "Libraries:   $ArduinoLibrariesPath"
Write-Host "Wrote $($lines.Count) lines to $outFile"
