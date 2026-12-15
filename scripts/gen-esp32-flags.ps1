# gen-esp32-flags.ps1
# Generate compile_flags.txt from scratch for an ESP32 Arduino sketch (Neovim + clangd).
#
# Usage:
#   .\gen-esp32-flags.ps1
#   .\gen-esp32-flags.ps1 -OutputDir "C:\path\to\sketch"
#
# If script execution is blocked:
#   powershell -ExecutionPolicy Bypass -File .\gen-esp32-flags.ps1

param(
    [string]$OutputDir = (Get-Location).Path
)

# ===== Configurable variables (empty = auto-detect) =====
$UserName = ""              # e.g. "cji"; empty = $env:USERNAME
$DocumentsPath = ""         # e.g. "D:\libraries\Documents"; empty = system Documents folder
$ArduinoLibrariesPath = ""  # e.g. "D:\libraries\Documents\Arduino\libraries"; empty = $DocumentsPath\Arduino\libraries
$ArduinoIdeLibrariesPath = "C:\Program Files\arduino-1.8.19\libraries"  # skipped if not found
$BoardVariant = "esp32"     # WROOM = esp32, S3 = esp32s3, C3 = esp32c3, S2 = esp32s2
$FlashModeDir = "dio_qspi"  # dio_qspi or qio_qspi, must match your board Flash Mode setting
$CppStandard = "gnu++17"
$ArduinoIdeVersion = "10819"  # Arduino IDE 1.8.19
$ExtraDefines = @()           # e.g. @("MY_DEFINE=1", "DEBUG")
$ExtraIncludeDirs = @()       # e.g. @("D:\some\library")
# ========================================================

if (-not $UserName) { $UserName = $env:USERNAME }
if (-not $DocumentsPath) { $DocumentsPath = [Environment]::GetFolderPath("MyDocuments") }
if (-not $ArduinoLibrariesPath) { $ArduinoLibrariesPath = Join-Path $DocumentsPath "Arduino\libraries" }

$Arduino15 = "C:\Users\$UserName\AppData\Local\Arduino15"
$Esp32Package = Join-Path $Arduino15 "packages\esp32"

function Get-LatestDir {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $dirs = Get-ChildItem -LiteralPath $Path -Directory
    if (-not $dirs) { return $null }
    ($dirs | Sort-Object {
        try { [version]$_.Name } catch { [version]"0.0" }
    } -Descending | Select-Object -First 1).FullName
}

$CoreDir = Get-LatestDir (Join-Path $Esp32Package "hardware\esp32")
$LibsDir = Get-LatestDir (Join-Path $Esp32Package "tools\esp32-libs")
$ToolchainDir = Get-LatestDir (Join-Path $Esp32Package "tools\esp-x32")

if (-not $CoreDir) { throw "ESP32 core not found under $Esp32Package\hardware\esp32" }
if (-not $LibsDir) { throw "esp32-libs not found under $Esp32Package\tools\esp32-libs" }
if (-not $ToolchainDir) { throw "esp-x32 toolchain not found under $Esp32Package\tools\esp-x32" }

$includeLines = New-Object System.Collections.Generic.List[string]
$seen = @{}

function Add-IncludeDir {
    param([string]$Path)
    if (-not $Path) { return }
    if ($Path -ne "." -and -not (Test-Path -LiteralPath $Path)) {
        Write-Warning "Skip missing include dir: $Path"
        return
    }
    $normalized = $Path -replace "\\", "/"
    if ($seen.ContainsKey($normalized)) { return }
    $seen[$normalized] = $true
    $includeLines.Add("-I$normalized")
}

function Add-IncludeTree {
    param([string]$Root, [string]$ExcludePattern = "")
    if (-not (Test-Path -LiteralPath $Root)) {
        Write-Warning "Skip missing include root: $Root"
        return
    }
    Add-IncludeDir $Root
    Get-ChildItem -LiteralPath $Root -Directory -Recurse | ForEach-Object {
        # Skip other chips' header dirs (riscv, esp32s3, esp32c3, ...):
        # if they are on the -I path, clangd may pick the wrong target's
        # header first (e.g. hal/cpu_hal.h -> riscv/rv_utils.h not found).
        if ($ExcludePattern -and $_.FullName -match $ExcludePattern) { return }
        Add-IncludeDir $_.FullName
    }
}

# Sketch folder itself
Add-IncludeDir "."

# Single include dirs
Add-IncludeDir (Join-Path $LibsDir "$FlashModeDir\include")
Add-IncludeDir (Join-Path $CoreDir "variants\$BoardVariant")
Add-IncludeDir (Join-Path $CoreDir "cores\esp32")
# Toolchain include dir holds xtensa/config/core-isa.h (XCHAL_* macros)
Add-IncludeDir (Join-Path $ToolchainDir "xtensa-esp-elf\include")
# NOTE: do not add xtensa sys-include here. clangd runs with a host target
# and already has MinGW system headers; mixing in picolibc/newlib headers
# causes typedef redefinitions (div_t, ...).
foreach ($dir in $ExtraIncludeDirs) { Add-IncludeDir $dir }

# Recursive include trees (clangd -I does not support /** like VS Code)
Add-IncludeTree (Join-Path $LibsDir "include") "\\(riscv|esp32s2|esp32s3|esp32c2|esp32c3|esp32c6|esp32h2|esp32p4|newlib)(\\|$)"
# ...but esp_newlib.h (in newlib/platform_include) is required by FreeRTOS
Add-IncludeDir (Join-Path $LibsDir "include\newlib\platform_include")
Add-IncludeTree $ArduinoLibrariesPath
Add-IncludeTree (Join-Path $Arduino15 "libraries")
Add-IncludeTree $ArduinoIdeLibrariesPath
Add-IncludeTree (Join-Path $CoreDir "libraries")

$lines = New-Object System.Collections.Generic.List[string]
$lines.Add("-xc++")
$lines.Add("-std=$CppStandard")
$lines.Add("-DARDUINO=$ArduinoIdeVersion")
$lines.Add("-DARDUINO_ESP32")
$lines.Add("-DARDUINO_ARCH_ESP32")
$lines.Add("-D__ESP32__")
# clangd runs with a host target, so __XTENSA__ is not predefined and some
# IDF headers (esp_cpu.h) fall through to the riscv branch. Define it.
$lines.Add("-D__XTENSA__")
$lines.Add("-Wno-vla-cxx-extension")
# Host MinGW headers + IDF newlib platform headers both define div_t etc.
$lines.Add("-Wno-typedef-redefinition")
$lines.Add("-Wno-redefinition")
# Some IDF headers use XCHAL_* macros without including core-isa.h first
# (the real compiler predefines them); force-include it for clangd.
# clangd ignores -include in compile_flags.txt, so extract the numeric
# XCHAL_* macros from core-isa.h and pass them as -D defines instead.
$coreIsa = Join-Path $ToolchainDir "xtensa-esp-elf\include\xtensa\config\core-isa.h"
if (Test-Path -LiteralPath $coreIsa) {
    $seenDefine = @{}
    foreach ($line in Get-Content -LiteralPath $coreIsa) {
        if ($line -match '^\s*#define\s+(XCHAL_[A-Z0-9_]+)\s+(\d+)\s*(/\*|$)') {
            $name = $Matches[1]
            if (-not $seenDefine.ContainsKey($name)) {
                $seenDefine[$name] = $true
                $lines.Add("-D$name=$($Matches[2])")
            }
        }
    }
}
foreach ($define in $ExtraDefines) { $lines.Add("-D$define") }
foreach ($line in $includeLines) { $lines.Add($line) }

if (-not (Test-Path -LiteralPath $OutputDir)) {
    New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
}
$OutputFile = Join-Path $OutputDir "compile_flags.txt"
[System.IO.File]::WriteAllLines($OutputFile, $lines, [System.Text.Encoding]::ASCII)

Write-Host "UserName:        $UserName"
Write-Host "Documents:       $DocumentsPath"
Write-Host "Arduino libs:    $ArduinoLibrariesPath"
Write-Host "ESP32 core:      $CoreDir"
Write-Host "esp32-libs:      $LibsDir"
Write-Host "Toolchain:       $ToolchainDir"
Write-Host "Generated:       $OutputFile ($($lines.Count) lines)"
