# gen-esp32-commands.ps1
# Generate compile_commands.json for an ESP32 Arduino sketch using
# arduino-cli, so clangd gets the exact compiler flags (no hand-made
# compile_flags.txt approximations).
#
# Usage:
#   .\gen-esp32-commands.ps1 -OutputDir "C:\path\to\sketch"
#
# Requires arduino-cli in PATH:
#   winget install ArduinoSA.CLI

param(
    [string]$OutputDir = (Get-Location).Path
)

# ===== Configurable variables (empty = auto-detect) =====
$UserName = ""        # e.g. "cji"; empty = $env:USERNAME
$ArduinoUserDir = ""  # folder containing libraries\; empty = auto-detect
$Fqbn = "esp32:esp32:esp32:PartitionScheme=huge_app"
# ========================================================

if (-not $UserName) { $UserName = $env:USERNAME }
$Arduino15 = "C:\Users\$UserName\AppData\Local\Arduino15"

if (-not (Get-Command arduino-cli -ErrorAction SilentlyContinue)) {
    Write-Error "arduino-cli not found in PATH. Install it first: winget install ArduinoSA.CLI"
    exit 1
}

if (-not $ArduinoUserDir) {
    if (Test-Path -LiteralPath "D:\libraries\Documents\Arduino\libraries") {
        $ArduinoUserDir = "D:\libraries\Documents\Arduino"
    } else {
        $docs = [Environment]::GetFolderPath("MyDocuments")
        $ArduinoUserDir = Join-Path $docs "Arduino"
    }
}

# Temporary arduino-cli config pointing at the existing Arduino15 data
# (ESP32 core already installed by Arduino IDE) and the user libraries.
$configFile = Join-Path $env:TEMP "arduino-cli-nvim.yaml"
@"
directories:
  data: $Arduino15
  user: $ArduinoUserDir
"@ | Set-Content -LiteralPath $configFile -Encoding ASCII

$buildDir = Join-Path $OutputDir "build"
& arduino-cli compile --only-compilation-database `
    --config-file $configFile `
    --fqbn $Fqbn `
    --build-path $buildDir `
    $OutputDir
if ($LASTEXITCODE -ne 0) {
    Write-Error "arduino-cli failed with exit code $LASTEXITCODE"
    exit $LASTEXITCODE
}

$commands = Join-Path $buildDir "compile_commands.json"
if (-not (Test-Path -LiteralPath $commands)) {
    # Some versions write it next to the sketch instead of the build dir
    $alt = Join-Path $OutputDir "compile_commands.json"
    if (Test-Path -LiteralPath $alt) {
        New-Item -ItemType Directory -Path $buildDir -Force | Out-Null
        Move-Item -LiteralPath $alt -Destination $commands -Force
    }
}
if (-not (Test-Path -LiteralPath $commands)) {
    Write-Error "compile_commands.json was not generated"
    exit 1
}

# arduino-cli only emits an entry for build/sketch/<name>.ino.cpp, so
# clangd has no compilation command for the .ino file itself
# (fe_expected_compiler_job). Clone that entry with the .ino path.
$entries = Get-Content -LiteralPath $commands -Raw | ConvertFrom-Json
$inoEntry = $entries | Where-Object { $_.file -match '\.ino\.cpp$' } | Select-Object -First 1
if ($inoEntry) {
    $inoName = [System.IO.Path]::GetFileNameWithoutExtension($inoEntry.file)
    $inoPath = Join-Path $OutputDir $inoName
    if (-not ($entries | Where-Object { $_.file -eq $inoPath })) {
        $clone = $inoEntry.PSObject.Copy()
        $clone.file = $inoPath
        if ($clone.command) {
            $clone.command = $clone.command.Replace($inoEntry.file, $inoPath)
        }
        if ($clone.arguments) {
            $args2 = @($clone.arguments | ForEach-Object {
                if ($_ -eq $inoEntry.file) { $inoPath } else { $_ }
            })
            # clang does not know the .ino extension; force C++ mode,
            # otherwise it produces no compiler job for the file.
            # -D__XTENSA__: clang does not predefine it for this target,
            # and esp_cpu.h otherwise falls into the riscv branch.
            $clone.arguments = @($args2[0], "-x", "c++", "-D__XTENSA__",
                "-Wno-typedef-redefinition", "-Wno-redefinition") + $args2[1..($args2.Count - 1)]
            # clangd may fail to query the xtensa driver for system includes
            # (sys/reent.h not found); add them explicitly.
            $toolchain = Get-ChildItem -LiteralPath (Join-Path $Arduino15 "packages\esp32\tools\esp-x32") -Directory |
                Sort-Object Name -Descending | Select-Object -First 1
            if ($toolchain) {
                # XCHAL_* macros from core-isa.h as -D defines
                $coreIsa = Join-Path $toolchain.FullName "xtensa-esp-elf\include\xtensa\config\core-isa.h"
                if (Test-Path -LiteralPath $coreIsa) {
                    $seenDefine = @{}
                    foreach ($line in Get-Content -LiteralPath $coreIsa) {
                        if ($line -match '^\s*#define\s+(XCHAL_[A-Z0-9_]+)\s+(\d+)\s*(/\*|$)') {
                            $name = $Matches[1]
                            if (-not $seenDefine.ContainsKey($name)) {
                                $seenDefine[$name] = $true
                                $clone.arguments += "-D$name=$($Matches[2])"
                            }
                        }
                    }
                }
                foreach ($sub in @("xtensa-esp-elf\sys-include", "picolibc\include", "xtensa-esp-elf\include")) {
                    $inc = Join-Path $toolchain.FullName $sub
                    if (Test-Path -LiteralPath $inc) {
                        $clone.arguments += "-I$inc"
                    }
                }
            }
        }
        $entries = @($entries) + $clone
        $entries | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $commands -Encoding ASCII
        Write-Host "Added clangd entry for $inoName"
    }
}

# .clangd: drop GCC-only xtensa flags clang rejects, and suppress the
# div_t typedef-redefinition diagnostic (host + newlib headers coexist).
# This is the standard setup used by PlatformIO/ESP-IDF Neovim users.
@"
CompileFlags:
  Remove:
    - -mlongcalls
    - -mtext-section-literals
    - -fstrict-volatile-bitfields
    - -fno-tree-switch-conversion
    - -fno-shrink-wrap
Diagnostics:
  Suppress:
    - redefinition_different_typedef
    - attribute_section_invalid_for_target
    - mismatched_exception_spec
    - conflicting_types
    - func_returning_array_function
"@ | Set-Content -LiteralPath (Join-Path $OutputDir ".clangd") -Encoding ASCII

# Keep only compile_commands.json + .clangd in the sketch folder:
# move the database out of build\ and delete the build folder.
$finalCommands = Join-Path $OutputDir "compile_commands.json"
Move-Item -LiteralPath $commands -Destination $finalCommands -Force
Remove-Item -LiteralPath $buildDir -Recurse -Force
$commands = $finalCommands

# Remove the hand-made compile_flags.txt so clangd uses the database
$oldFlags = Join-Path $OutputDir "compile_flags.txt"
if (Test-Path -LiteralPath $oldFlags) {
    Remove-Item -LiteralPath $oldFlags -Force
    Write-Host "Removed old compile_flags.txt"
}

Write-Host "Arduino user dir: $ArduinoUserDir"
Write-Host "FQBN:             $Fqbn"
Write-Host "Generated:        $commands"
