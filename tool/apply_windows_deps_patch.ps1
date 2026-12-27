# 修复 Windows 构建中 pdfx / media_kit 预编译库下载失败的问题（幂等）。
# 用法： pwsh tool/apply_windows_deps_patch.ps1
# 说明： 补丁写入的是依赖解析后的实际目录（.dart_tool/package_config.json 指向的
#       pub cache / git cache / 本地 path 包），不属于本仓库；
#       flutter clean 不会清掉，但升级插件版本或 pub cache repair 后会恢复原版，需重新执行本脚本。
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$patchDir = Join-Path $PSScriptRoot 'windows_deps_patches'
$pubCache = if ($env:PUB_CACHE) { $env:PUB_CACHE } else { Join-Path $env:LOCALAPPDATA 'Pub\Cache' }

# 1) pdfium 本地目录（pdfx 补丁依赖）
$pdfiumConfig = 'C:/pdfium/extracted/PDFiumConfig.cmake'
if (-not (Test-Path -LiteralPath $pdfiumConfig)) {
  throw '缺少 pdfium：请先将 pdfium-win-x64.tgz 解压到 C:/pdfium/extracted（需包含 PDFiumConfig.cmake）'
}

# 2) mpv / ANGLE 归档（media_kit 补丁优先读取本仓库 third_party/windows_deps）
$archives = [ordered]@{
  'mpv-dev-x86_64-20230924-git-652a1dd.7z' = @{
    Md5  = 'a832ef24b3a6ff97cd2560b5b9d04cd8'
    Urls = @(
      'https://github.com/media-kit/libmpv-win32-video-build/releases/download/2023-09-24/mpv-dev-x86_64-20230924-git-652a1dd.7z',
      'https://gh-proxy.com/https://github.com/media-kit/libmpv-win32-video-build/releases/download/2023-09-24/mpv-dev-x86_64-20230924-git-652a1dd.7z'
    )
  }
  'ANGLE.7z' = @{
    Md5  = 'e866f13e8d552348058afaafe869b1ed'
    Urls = @(
      'https://github.com/alexmercerind/flutter-windows-ANGLE-OpenGL-ES/releases/download/v1.0.1/ANGLE.7z',
      'https://gh-proxy.com/https://github.com/alexmercerind/flutter-windows-ANGLE-OpenGL-ES/releases/download/v1.0.1/ANGLE.7z'
    )
  }
}

$depsDir = Join-Path $repoRoot 'third_party\windows_deps'
New-Item -ItemType Directory -Force -Path $depsDir | Out-Null

foreach ($name in $archives.Keys) {
  $dest = Join-Path $depsDir $name
  $part = "$dest.part"
  $ok = (Test-Path -LiteralPath $dest) -and
        ((Get-FileHash -LiteralPath $dest -Algorithm MD5).Hash.ToLower() -eq $archives[$name].Md5)
  if (-not $ok) {
    foreach ($url in $archives[$name].Urls) {
      try {
        Write-Host "下载 $name <- $url"
        Invoke-WebRequest -Uri $url -OutFile $part -TimeoutSec 300
        if ((Get-FileHash -LiteralPath $part -Algorithm MD5).Hash.ToLower() -eq $archives[$name].Md5) {
          Move-Item -LiteralPath $part -Destination $dest -Force
          $ok = $true
          break
        }
        Write-Warning 'MD5 不匹配，尝试下一个来源'
        Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
      } catch {
        Write-Warning "下载失败：$($_.Exception.Message)"
        Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
      }
    }
  }
  if (-not $ok) { throw "无法获取 $name（所有来源均失败）" }
  Write-Host "OK  $name"
}

# 3) 收集需要打补丁的插件实际目录
$patches = @(
  @{ Name = 'pdfx'; Version = '2.9.2'; Marker = 'C:/pdfium/extracted'; Template = 'pdfx_windows_CMakeLists.txt' },
  @{ Name = 'media_kit_libs_windows_video'; Version = '1.0.11'; Marker = 'Using bundled archive'; Template = 'media_kit_libs_windows_video_windows_CMakeLists.txt' }
)
$patchByName = @{}
foreach ($p in $patches) { $patchByName[$p.Name] = $p }

$targets = [ordered]@{}
function Add-Target([string]$name, [string]$dir) {
  if ([string]::IsNullOrWhiteSpace($dir)) { return }
  $cmake = Join-Path $dir 'windows\CMakeLists.txt'
  if (-not (Test-Path -LiteralPath $cmake)) { return }
  $key = $cmake.ToLowerInvariant()
  if (-not $targets.Contains($key)) {
    $targets[$key] = @{ Name = $name; Dir = $dir; CMake = $cmake }
  }
}

# 3.1 当前项目实际解析到的包（覆盖 hosted / git / path 三种来源）
$packageConfig = Join-Path $repoRoot '.dart_tool\package_config.json'
if (Test-Path -LiteralPath $packageConfig) {
  $pc = Get-Content -LiteralPath $packageConfig -Raw | ConvertFrom-Json
  foreach ($pkg in $pc.packages) {
    $name = [string]$pkg.name
    if (-not $patchByName.ContainsKey($name)) { continue }
    $uri = [string]$pkg.rootUri
    try {
      if ($uri -match '^file:') {
        $dir = ([uri]$uri).LocalPath
      } else {
        $dir = [System.IO.Path]::GetFullPath((Join-Path (Split-Path $packageConfig -Parent) $uri))
      }
    } catch { continue }
    Add-Target $name $dir
  }
}

# 3.2 pub cache hosted（覆盖本项目尚未解析到的其它源）
$hostedRoot = Join-Path $pubCache 'hosted'
if (Test-Path -LiteralPath $hostedRoot) {
  foreach ($h in Get-ChildItem -LiteralPath $hostedRoot -Directory) {
    foreach ($p in $patches) {
      Get-ChildItem -LiteralPath $h.FullName -Directory -Filter "$($p.Name)-*" -ErrorAction SilentlyContinue |
        ForEach-Object { Add-Target $p.Name $_.FullName }
    }
  }
}

# 3.3 pub cache git（如从 gitcode 拉取的 flutter_pdfx）
$gitRoot = Join-Path $pubCache 'git'
if (Test-Path -LiteralPath $gitRoot) {
  foreach ($g in Get-ChildItem -LiteralPath $gitRoot -Directory -ErrorAction SilentlyContinue) {
    Add-Target 'pdfx' (Join-Path $g.FullName 'packages\pdfx')
  }
}

if ($targets.Count -eq 0) {
  throw "未找到 pdfx / media_kit_libs_windows_video 的插件目录，请先执行 flutter pub get（pub cache：$pubCache）"
}

# 4) 应用补丁
$applied = 0
foreach ($t in $targets.Values) {
  $patch = $patchByName[$t.Name]
  $version = $null
  $pubspec = Join-Path $t.Dir 'pubspec.yaml'
  if (Test-Path -LiteralPath $pubspec) {
    $m = Select-String -LiteralPath $pubspec -Pattern '^version:\s*(\S+)' | Select-Object -First 1
    if ($m) { $version = $m.Matches[0].Groups[1].Value }
  }
  if ($version -and $version -ne $patch.Version) {
    Write-Warning "跳过 $($t.CMake)：版本 $version 与模板版本 $($patch.Version) 不一致，请核对模板"
    continue
  }
  $content = Get-Content -LiteralPath $t.CMake -Raw
  if ($content.Contains($patch.Marker)) {
    Write-Host "已打补丁 $($t.Name) ($($t.CMake))"
    continue
  }
  Copy-Item -LiteralPath (Join-Path $patchDir $patch.Template) -Destination $t.CMake -Force
  Write-Host "已应用补丁 $($t.Name) ($($t.CMake))"
  $applied++
}
Write-Host "完成（本次新应用 $applied 个补丁）。之后直接 flutter build windows 即可。"
