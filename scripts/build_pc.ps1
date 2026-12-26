$ErrorActionPreference = 'Stop'

Write-Host '=== Building YT-Control PC Package ===' -ForegroundColor Cyan

# 1. Build Flutter web release
Write-Host 'Step 1: Running flutter build web --release...'
flutter build web --release
if ($LASTEXITCODE -ne 0) {
    throw "flutter build web --release failed with exit code $LASTEXITCODE"
}

# 2. Copy build\web to build\pc\web
$pcDir = Join-Path $PWD 'build\pc'
$pcWebDir = Join-Path $pcDir 'web'
$srcWebDir = Join-Path $PWD 'build\web'

Write-Host "Step 2: Copying $srcWebDir to $pcWebDir..."
if (-not (Test-Path $pcDir)) {
    New-Item -ItemType Directory -Path $pcDir -Force | Out-Null
}
if (Test-Path $pcWebDir) {
    Remove-Item -Path $pcWebDir -Recurse -Force
}
Copy-Item -Path $srcWebDir -Destination $pcWebDir -Recurse -Force

# 3. Compile pure-Dart PC bridge executable (Dart 3.12+ uses `dart build cli` when transitive packages declare build hooks)
$cliOutDir = Join-Path $PWD 'build\pc_cli'
$exePath = Join-Path $pcDir 'YT-Control.exe'
Write-Host "Step 3: Compiling bin\yt_control_pc.dart via dart build cli..."
if (Test-Path $cliOutDir) {
    Remove-Item -Path $cliOutDir -Recurse -Force
}
dart build cli -t bin\yt_control_pc.dart -o $cliOutDir
if ($LASTEXITCODE -ne 0) {
    throw "dart build cli failed with exit code $LASTEXITCODE"
}
$builtExe = Join-Path $cliOutDir 'bundle\bin\yt_control_pc.exe'
if (-not (Test-Path $builtExe)) {
    throw "Expected compiled executable not found: $builtExe"
}
Copy-Item -Path $builtExe -Destination $exePath -Force
$builtLibDir = Join-Path $cliOutDir 'bundle\lib'
if (Test-Path $builtLibDir) {
    Copy-Item -Path (Join-Path $builtLibDir '*') -Destination $pcDir -Recurse -Force
}

# 4. Verify artifacts exist and print sizes
$indexPath = Join-Path $pcWebDir 'index.html'
if (-not (Test-Path $exePath)) {
    throw "Missing compiled executable: $exePath"
}
if (-not (Test-Path $indexPath)) {
    throw "Missing web entry file: $indexPath"
}

$exeSize = (Get-Item $exePath).Length
$indexSize = (Get-Item $indexPath).Length
$exeMb = [Math]::Round($exeSize / 1MB, 2)

Write-Host '=== Build Complete ===' -ForegroundColor Green
Write-Host ("EXE:        {0} ({1} bytes / {2} MB)" -f $exePath, $exeSize, $exeMb)
Write-Host ("index.html: {0} ({1} bytes)" -f $indexPath, $indexSize)
