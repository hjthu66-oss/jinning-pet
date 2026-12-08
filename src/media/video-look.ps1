param(
  [Parameter(Mandatory = $true)][string]$Video,
  [int]$Frames = 3,
  [switch]$Quiet
)

# video-look.ps1 -- 真的"看"一段视频：抽几帧交给视觉模型，再合成一句描述
#
# 为什么需要它：
#   她以前会说自己"刷到视频"，其实没有能力看。现在给她真能力：
#   拿到视频文件 → ffmpeg 抽 3 帧 → vision.ps1 逐帧描述 → 合成一段话。
#   拿不到原文件或 ffmpeg 缺失时，如实说"看不了"，不许编。
#
# 依赖：D:\dsh-pet-tools\tools\ffmpeg\bin\ffmpeg.exe（或 PATH 里的 ffmpeg）、vision.ps1
$ErrorActionPreference = 'Continue'
$d = $PSScriptRoot

$ffmpeg = Join-Path $d 'tools\ffmpeg\ffmpeg.exe'
if (-not (Test-Path $ffmpeg)) { $ffmpeg = Join-Path $d 'tools\ffmpeg\bin\ffmpeg.exe' }
if (-not (Test-Path $ffmpeg)) {
  $c = Get-Command ffmpeg -ErrorAction SilentlyContinue
  if ($c) { $ffmpeg = $c.Source } else { $ffmpeg = '' }
}
if (-not $ffmpeg) { Write-Output '（没装 ffmpeg，视频看不了）'; exit 1 }
if (-not (Test-Path $Video)) { Write-Output ('（找不到视频文件：' + $Video + '）'); exit 1 }

$vision = Join-Path $d 'vision.ps1'
if (-not (Test-Path $vision)) { Write-Output '（视觉模型脚本不在，看不了）'; exit 1 }

$tmpDir = Join-Path $env:TEMP ('vid-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null

# 取时长（ffmpeg -i 输出里读 Duration），拿不到就按 10 秒估
$durSec = 10.0
try {
  $probe = (& $ffmpeg -hide_banner -i $Video 2>&1 | Out-String)
  $m = [regex]::Match($probe, 'Duration:\s*(\d+):(\d+):(\d+(?:\.\d+)?)')
  if ($m.Success) {
    $durSec = ([int]$m.Groups[1].Value) * 3600 + ([int]$m.Groups[2].Value) * 60 + [double]$m.Groups[3].Value
  }
} catch { }
if ($durSec -lt 1) { $durSec = 1 }

# 在 10% / 40% / 70% 处抽帧（避开片头片尾）
$desc = @()
$tried = 0
foreach ($pct in @(0.1, 0.4, 0.7)) {
  if ($tried -ge $Frames) { break }
  $t = [Math]::Round($durSec * $pct, 2)
  $imgP = Join-Path $tmpDir ('f' + $tried + '.jpg')
  try {
    & $ffmpeg -hide_banner -loglevel error -y -ss $t -i $Video -frames:v 1 -vf 'scale=640:-2' $imgP 2>&1 | Out-Null
  } catch { }
  if (Test-Path $imgP) {
    $vdesc = ''
    try { $vdesc = (& powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $vision -Path $imgP 2>&1 | Out-String).Trim() } catch { }
    if ($vdesc) { $desc += ('第 ' + [math]::Round($t, 1) + ' 秒：' + $vdesc) }
    $tried++
  }
}

Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue

if ($desc.Count -eq 0) {
  Write-Output '（视频我抽不出画面，可能格式不支持或是音频文件）'
  exit 1
}

if (-not $Quiet) {
  Write-Output ('视频约 ' + [math]::Round($durSec, 1) + ' 秒，画面是这样的：')
  foreach ($x in $desc) { Write-Output ('· ' + $x) }
}
exit 0
