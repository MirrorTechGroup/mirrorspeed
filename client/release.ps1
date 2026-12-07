# MirrorSpeed VPN - Build & Release Script
# Usage:
#   .\release.ps1 1.0.1
#   .\release.ps1 1.0.1 -SkipAndroid
#   .\release.ps1 1.0.1 -SkipWindows
#   .\release.ps1 1.0.1 -DryRun

param(
    [Parameter(Mandatory=$true, Position=0)]
    [string]$Version,
    [switch]$SkipAndroid,
    [switch]$SkipWindows,
    [switch]$DryRun,
    # Re-release ONLY the Windows artifact for an already-published tag:
    # skips Android, skips the version bump, and reuses the existing GitHub
    # Release + tag (clobber-uploads the new zip + refreshes the CN mirror).
    [switch]$WindowsOnly,
    # Skip `flutter clean` + `flutter pub get` and build with `--no-pub` (use the
    # already-resolved .dart_tool). Use when the machine can't reach pub.dev
    # (e.g. advisories endpoint returns 403) but deps are unchanged + cached.
    [switch]$NoPub
)

if ($WindowsOnly) { $SkipAndroid = $true }
$PUB = if ($NoPub) { @('--no-pub') } else { @() }

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# --- Config ------------------------------------------------------------------
# Secrets come from environment variables - never hardcode them here.
# Set before running (PowerShell profile or a local, gitignored script):
#   $env:MS_SUPABASE_ANON = '<supabase anon key>'          # baked into the app build
$SUPABASE_URL  = 'https://yqckjzfwibklwokialac.supabase.co'
$SUPABASE_ANON = $env:MS_SUPABASE_ANON
$API_BASE      = 'https://www.mirrorspeed.com'
$GITHUB_REPO   = 'MirrorTechGroup/mirrorspeed'
$TAG           = "v$Version"

$DEFINES = @(
    "--dart-define=SUPABASE_URL=$SUPABASE_URL",
    "--dart-define=SUPABASE_ANON_KEY=$SUPABASE_ANON",
    "--dart-define=API_BASE=$API_BASE"
)

# Single APK (flavors merged; shell switches by device locale at runtime).
# --split-per-abi yields one clean single-ABI APK each; we ship arm64-v8a.
$APK_SRC = "build\app\outputs\flutter-apk\app-arm64-v8a-release.apk"
$APK_DST = "build\MirrorSpeed-$Version-android.apk"
# App Bundle for Google Play (Play delivers per-device ABI).
$AAB_SRC = "build\app\outputs\bundle\release\app-release.aab"
$AAB_DST = "build\MirrorSpeed-$Version-android.aab"
$WIN_SRC = "build\windows\x64\runner\Release"
$WIN_DST = "build\MirrorSpeed-$Version-windows.zip"

# --- Helpers -----------------------------------------------------------------
function Step([string]$msg)  { Write-Host "`n--- $msg" -ForegroundColor Cyan }
function Ok([string]$msg)    { Write-Host "  [OK] $msg" -ForegroundColor Green }
function Warn([string]$msg)  { Write-Host "  [WARN] $msg" -ForegroundColor Yellow }
function Fail([string]$msg)  { Write-Host "  [FAIL] $msg" -ForegroundColor Red; exit 1 }

# --- Pre-flight checks -------------------------------------------------------
Step "Pre-flight checks"

if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
    Fail "flutter not found. Install Flutter SDK first."
}
Ok "flutter found"

if (-not $SUPABASE_ANON) { Fail "Set `$env:MS_SUPABASE_ANON before running (Supabase anon key for the build)." }
Ok "build secrets present"

if (-not $DryRun) {
    if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
        Fail "gh CLI not found. Install with: winget install GitHub.cli"
    }
    gh auth status | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Fail "gh not logged in. Run: gh auth login"
    }
    Ok "gh CLI authenticated"

    $existingTag = git tag -l $TAG 2>$null
    if ($existingTag -and -not $WindowsOnly) {
        Fail "Tag $TAG already exists. Delete first: git tag -d $TAG  then  git push origin --delete $TAG"
    }
    if ($WindowsOnly -and -not $existingTag) {
        Fail "-WindowsOnly expects tag $TAG to already exist, but it does not."
    }
}

New-Item -ItemType Directory -Path build -Force | Out-Null
Ok "Version=$Version  Tag=$TAG  DryRun=$DryRun"

# --- Bump version in pubspec.yaml and lib/version.dart -----------------------
if ($WindowsOnly) {
    Step "Skipping version bump (-WindowsOnly re-release of existing $TAG)"
}
if (-not $WindowsOnly) {
Step "Bumping version files to $Version"
$pubspecPath  = Join-Path $PSScriptRoot "pubspec.yaml"
$versionDart  = Join-Path $PSScriptRoot "lib\version.dart"

# Use Python to safely edit pubspec.yaml (avoids PowerShell UTF-8/encoding issues)
$pyScript = @"
import re, sys
path = sys.argv[1]
ver  = sys.argv[2]
with open(path, encoding='utf-8') as f:
    txt = f.read()
m = re.search(r'^version:\s+[\d.]+\+(\d+)', txt, re.MULTILINE)
build = (int(m.group(1)) + 1) if m else 1
new_ver_line = f'version: {ver}+{build}'
# Only replace the standalone version: line (not inside description or comments)
txt2 = re.sub(r'^version:\s+[\d.]+\+\d+', new_ver_line, txt, flags=re.MULTILINE)
with open(path, 'w', encoding='utf-8') as f:
    f.write(txt2)
print(f'{ver}+{build}')
"@
$pyScript | Out-File -Encoding utf8 -FilePath "$env:TEMP\bump_pubspec.py"
$newVerFull = python "$env:TEMP\bump_pubspec.py" "$pubspecPath" "$Version" 2>&1
if ($LASTEXITCODE -ne 0) { Fail "Failed to update pubspec.yaml: $newVerFull" }
Ok "pubspec.yaml → version: $newVerFull"

# Write version.dart using Python to ensure UTF-8 without BOM
$pyDart = @"
import sys
path, ver = sys.argv[1], sys.argv[2]
content = f'''// Auto-updated by the release script -- do not edit manually.
// Keep in sync with pubspec.yaml version field.
const String kAppVersion = '{ver}';
'''
with open(path, 'w', encoding='utf-8') as f:
    f.write(content)
"@
$pyDart | Out-File -Encoding utf8 -FilePath "$env:TEMP\write_version_dart.py"
python "$env:TEMP\write_version_dart.py" "$versionDart" "$Version" 2>&1
if ($LASTEXITCODE -ne 0) { Fail "Failed to update lib/version.dart" }
Ok "lib/version.dart → kAppVersion = '$Version'"
}  # end if (-not $WindowsOnly) version bump

# --- Stop stale Gradle/Kotlin daemons BEFORE cleaning ------------------------
Step "Stopping Gradle daemons + cleaning build cache"
Write-Host "  Stopping Gradle/Kotlin daemons..."
$androidGradlew = Join-Path $PSScriptRoot "android\gradlew.bat"
if (Test-Path $androidGradlew) {
    $ErrorActionPreference = 'Continue'
    & $androidGradlew --stop 2>$null
    $ErrorActionPreference = 'Stop'
}
# Also kill any lingering java processes from previous builds
Get-Process java -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 2

if ($NoPub) {
    Warn "NoPub: skipping 'flutter clean' + 'flutter pub get' (building with --no-pub against cached .dart_tool)"
} else {
    $ErrorActionPreference = 'Continue'; flutter clean;   $ec = $LASTEXITCODE; $ErrorActionPreference = 'Stop'
    if ($ec -ne 0) { Fail "flutter clean failed" }
    $ErrorActionPreference = 'Continue'; flutter pub get; $ec = $LASTEXITCODE; $ErrorActionPreference = 'Stop'
    if ($ec -ne 0) { Fail "flutter pub get failed" }
    Ok "Clean done"
}

# --- Build Android APK (clean arm64-v8a via abiFilters) + App Bundle (Play) --
if (-not $SkipAndroid) {
    # Clean single-ABI APK: abiFilters strips EVERY non-arm64 native lib (incl.
    # third-party jniLibs), avoiding the malformed "arm64 complete + other ABIs
    # partial" package that some installers reject with "parse failed".
    Step "Building Android APK (clean arm64-v8a via --split-per-abi)"
    $t0 = Get-Date

    $ErrorActionPreference = 'Continue'
    $apkArgs = @('build','apk','--release','--split-per-abi','--no-tree-shake-icons') + $PUB + $DEFINES
    flutter @apkArgs
    $ec = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    if ($ec -ne 0) { Fail "flutter build apk failed" }

    if (-not (Test-Path $APK_SRC)) { Fail "APK not found at: $APK_SRC" }
    Copy-Item $APK_SRC $APK_DST -Force

    $mb  = [math]::Round((Get-Item $APK_DST).Length / 1MB, 1)
    $sec = [math]::Round(((Get-Date) - $t0).TotalSeconds)
    Ok "APK ready: $APK_DST  ($mb MB, ${sec}s)"

    # App Bundle for Google Play (all ABIs; Play splits per-device). MS_TARGET_ABI
    # is intentionally NOT set here so the bundle keeps every architecture.
    Step "Building Android App Bundle (.aab - Google Play)"
    $t0 = Get-Date
    $ErrorActionPreference = 'Continue'
    $aabArgs = @('build','appbundle','--release','--no-tree-shake-icons') + $PUB + $DEFINES
    flutter @aabArgs
    $ec = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    if ($ec -ne 0) { Fail "flutter build appbundle failed" }
    if (-not (Test-Path $AAB_SRC)) { Fail "AAB not found at: $AAB_SRC" }
    Copy-Item $AAB_SRC $AAB_DST -Force
    $mb  = [math]::Round((Get-Item $AAB_DST).Length / 1MB, 1)
    $sec = [math]::Round(((Get-Date) - $t0).TotalSeconds)
    Ok "AAB ready: $AAB_DST  ($mb MB, ${sec}s)"
} else {
    Warn "Skipping Android build"
}

# --- Build Windows -----------------------------------------------------------
if (-not $SkipWindows) {
    Step "Building Windows"
    $t0 = Get-Date

    # --obfuscate replaces Dart class/function names with random identifiers
    # --split-debug-info keeps debug symbols separate (required with --obfuscate)
    $ErrorActionPreference = 'Continue'
    $winArgs = @('build','windows','--release','--no-tree-shake-icons','--obfuscate','--split-debug-info=build/debug_symbols/windows') + $PUB + $DEFINES
    flutter @winArgs
    $ec = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    if ($ec -ne 0) { Fail "flutter build windows failed" }

    if (-not (Test-Path $WIN_SRC)) { Fail "Windows build dir not found: $WIN_SRC" }

    # --- Post-build: rename tell-tale DLL names --------------------------------
    # Patches PE import-table strings in-place (same byte length = no RVA shift)
    # then renames the actual files to match.
    #
    # Mappings (all replacements are the same byte length as the original):
    #   flutter_windows.dll                      (19) -> app_core_render.dll                      (19)
    #   wireguard_flutter_plugin.dll             (28) -> ms_network_security_core.dll             (28)
    #   flutter_secure_storage_windows_plugin.dll(41) -> ms_secure_data_store_windows_plugin_x.dll(41)
    #
    # NOTE: flutter_assets folder is NOT renamed.
    # Flutter engine loads MaterialIcons and all assets from data\flutter_assets\.
    # Renaming the folder breaks font loading → all icons render as blank boxes.
    # The Flutter engine stores this path as UTF-16 wide strings internally,
    # which a simple ASCII byte-patch cannot fix.
    #
    # NOTE: wireguard.dll and wireguard_svc.exe are NOT renamed.
    # They use UTF-16 wide strings internally to reference each other,
    # which a simple ASCII byte-patch cannot fix without breaking VPN functionality.

    Step "Obfuscating Windows build (DLL rename + asset folder rename)"

    function Patch-PE {
        param(
            [string]$File,
            [string]$OldStr,
            [string]$NewStr
        )
        if (-not (Test-Path $File)) { return }
        $old = [System.Text.Encoding]::ASCII.GetBytes($OldStr + "`0")
        $new = [System.Text.Encoding]::ASCII.GetBytes($NewStr + "`0")
        if ($old.Length -ne $new.Length) {
            Write-Host "  [SKIP] Length mismatch for '$OldStr' vs '$NewStr'" -ForegroundColor Yellow
            return
        }
        $bytes = [System.IO.File]::ReadAllBytes($File)
        $hits  = 0
        for ($i = 0; $i -le ($bytes.Length - $old.Length); $i++) {
            $match = $true
            for ($j = 0; $j -lt $old.Length; $j++) {
                if ($bytes[$i + $j] -ne $old[$j]) { $match = $false; break }
            }
            if ($match) {
                for ($j = 0; $j -lt $new.Length; $j++) { $bytes[$i + $j] = $new[$j] }
                $hits++
            }
        }
        [System.IO.File]::WriteAllBytes($File, $bytes)
        if ($hits -gt 0) {
            Write-Host ("  Patched {0}: '{1}' x{2}" -f ([System.IO.Path]::GetFileName($File)), $OldStr, $hits)
        }
    }

    # Patch ALL exe/dll files in the release dir for every rename
    $allBinaries = Get-ChildItem -Path $WIN_SRC -Include "*.exe","*.dll" -Recurse

    foreach ($bin in $allBinaries) {
        Patch-PE $bin.FullName "flutter_windows.dll"                       "app_core_render.dll"
        Patch-PE $bin.FullName "amneziawg_flutter_plugin.dll"              "ms_network_security_core.dll"
        Patch-PE $bin.FullName "flutter_secure_storage_windows_plugin.dll" "ms_secure_data_store_windows_plugin_x.dll"
        # flutter_assets NOT patched/renamed — see comment above
    }

    # Rename DLL / EXE files (Move-Item -Force overwrites if target already exists)
    if (Test-Path "$WIN_SRC\flutter_windows.dll") {
        Move-Item "$WIN_SRC\flutter_windows.dll" "$WIN_SRC\app_core_render.dll" -Force
        Ok "flutter_windows.dll -> app_core_render.dll"
    }
    if (Test-Path "$WIN_SRC\amneziawg_flutter_plugin.dll") {
        Move-Item "$WIN_SRC\amneziawg_flutter_plugin.dll" "$WIN_SRC\ms_network_security_core.dll" -Force
        Ok "amneziawg_flutter_plugin.dll -> ms_network_security_core.dll"
    }
    if (Test-Path "$WIN_SRC\flutter_secure_storage_windows_plugin.dll") {
        Move-Item "$WIN_SRC\flutter_secure_storage_windows_plugin.dll" "$WIN_SRC\ms_secure_data_store_windows_plugin_x.dll" -Force
        Ok "flutter_secure_storage_windows_plugin.dll -> ms_secure_data_store_windows_plugin_x.dll"
    }



    Ok "Obfuscation done"

    Write-Host "  Packaging as ZIP..."
    if (Test-Path $WIN_DST) { Remove-Item $WIN_DST -Force }
    Compress-Archive -Path "$WIN_SRC\*" -DestinationPath $WIN_DST

    $mb  = [math]::Round((Get-Item $WIN_DST).Length / 1MB, 1)
    $sec = [math]::Round(((Get-Date) - $t0).TotalSeconds)
    Ok "Windows ZIP ready: $WIN_DST  ($mb MB, ${sec}s)"
} else {
    Warn "Skipping Windows build"
}

# --- DryRun: stop here -------------------------------------------------------
if ($DryRun) {
    Write-Host "`nDryRun complete. Artifacts:" -ForegroundColor Green
    if (Test-Path $APK_DST) { Write-Host "  APK: $APK_DST" }
    if (Test-Path $WIN_DST)        { Write-Host "  WIN:          $WIN_DST" }
    exit 0
}

# --- Create GitHub Release ---------------------------------------------------
if ($WindowsOnly) {
    Step "Re-releasing Windows only — reusing existing tag/release $TAG"
}
if (-not $WindowsOnly) {
Step "Creating GitHub Release: $TAG"

# Release notes: prefer release-notes/<version>.md (bilingual; sections marked
# with <!--LANG:zh--> / <!--LANG:en-->). The /download changelog picks the
# section matching the site language; GitHub's release page shows both.
# NOTE: this .ps1 is kept ASCII-only on purpose — Windows PowerShell 5.1 reads
# a non-ASCII script under the system codepage (GBK here) and mangles it, which
# breaks here-strings. All CJK lives in the UTF-8 .md files, read below.
# If the file is missing, fall back to an English stub and warn (so we never
# publish stale/wrong notes); add the .md and re-run `gh release edit`.
$notesFile = Join-Path $PSScriptRoot "release-notes\$Version.md"
if (Test-Path $notesFile) {
    $notes = [System.IO.File]::ReadAllText($notesFile, [System.Text.Encoding]::UTF8)
    Ok "Release notes: release-notes\$Version.md"
} else {
    Warn "release-notes\$Version.md not found - using English stub (add the file + gh release edit --notes-file to fix)"
    $notes = @"
## MirrorSpeed VPN v$Version
- Release notes to be added

### Install
**Android**: download the APK and install (allow unknown sources)
**Windows**: download the ZIP, extract and run mirrorspeed_vpn.exe (first launch: right-click -> Run as administrator)
"@
}

$ErrorActionPreference = 'Continue'
git tag $TAG
$ec = $LASTEXITCODE
$ErrorActionPreference = 'Stop'
if ($ec -ne 0) { Fail "git tag failed" }

$ErrorActionPreference = 'Continue'
git push origin $TAG
$ec = $LASTEXITCODE
$ErrorActionPreference = 'Stop'
if ($ec -ne 0) { Fail "git push tag failed" }
Ok "Tag $TAG pushed"

# 用 --notes-file（UTF-8，无 BOM）传说明：含中文与 → 等字符时比多行 --notes 参数更稳，
# 不受控制台代码页/参数转义影响。
$notesTmp = Join-Path $env:TEMP "ms-release-notes-$Version.md"
[System.IO.File]::WriteAllText($notesTmp, $notes, (New-Object System.Text.UTF8Encoding($false)))
$ErrorActionPreference = 'Continue'
gh release create $TAG `
    --repo $GITHUB_REPO `
    --title "MirrorSpeed VPN v$Version" `
    --notes-file $notesTmp
$ec = $LASTEXITCODE
$ErrorActionPreference = 'Stop'
Remove-Item $notesTmp -ErrorAction SilentlyContinue
if ($ec -ne 0) { Fail "gh release create failed" }
Ok "GitHub Release created"
}  # end if (-not $WindowsOnly) tag + release creation

# --- Upload artifacts --------------------------------------------------------
Step "Uploading artifacts"

if ((-not $SkipAndroid) -and (Test-Path $APK_DST)) {
    Write-Host "  Uploading APK..."
    $ErrorActionPreference = 'Continue'; gh release upload $TAG $APK_DST --repo $GITHUB_REPO --clobber; $ec = $LASTEXITCODE; $ErrorActionPreference = 'Stop'
    if ($ec -ne 0) { Fail "APK upload failed" }
    Ok "APK uploaded"
}

if ((-not $SkipAndroid) -and (Test-Path $AAB_DST)) {
    Write-Host "  Uploading AAB (Google Play)..."
    $ErrorActionPreference = 'Continue'; gh release upload $TAG $AAB_DST --repo $GITHUB_REPO --clobber; $ec = $LASTEXITCODE; $ErrorActionPreference = 'Stop'
    if ($ec -ne 0) { Warn "AAB upload failed (non-fatal)" } else { Ok "AAB uploaded" }
}

if ((-not $SkipWindows) -and (Test-Path $WIN_DST)) {
    Write-Host "  Uploading Windows ZIP..."
    $ErrorActionPreference = 'Continue'; gh release upload $TAG $WIN_DST --repo $GITHUB_REPO --clobber; $ec = $LASTEXITCODE; $ErrorActionPreference = 'Stop'
    if ($ec -ne 0) { Fail "Windows ZIP upload failed" }
    Ok "Windows ZIP uploaded"
}

# 国内下载已改为 GitHub Releases + ghproxy（见 /api/releases/latest），无需再传 Vercel Blob。
#
# 不再调用 /api/revalidate：/download 页是客户端组件，运行时用
# fetch('/api/releases/latest', {cache:'no-store'}) 实时取数据，而该 API 本身
# force-dynamic + no-store，两处都无缓存可清，revalidate 纯属多余。

# --- Done --------------------------------------------------------------------
Write-Host ""
Write-Host "Release complete!" -ForegroundColor Green
Write-Host "  Release : https://github.com/$GITHUB_REPO/releases/tag/$TAG"
Write-Host "  Download: $API_BASE/download"
Write-Host ""
