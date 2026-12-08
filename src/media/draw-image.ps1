# 鱼图生图：调智谱 CogView 生成图片并下载到本地
param(
  [string]$Prompt = '',
  [string]$PromptFile = '',
  [string]$Size = '1024x1024',
  [string]$OutFile = '',
  [string]$Model = 'auto',
  [switch]$Self,
  [string]$Ref = ''   # 2026-11-12 实测：CogView /images/generations 是纯文生图端点，此参数当前被忽略（保留备用，换 img2img 端点再用）
)

$ErrorActionPreference = 'Stop'
$root = 'D:\dsh-pet-tools'
$keyFile = Join-Path $root 'vision-key.txt'
$api = 'https://open.bigmodel.cn/api/paas/v4/images/generations'

if (-not $Prompt -and $PromptFile) {
  if (-not (Test-Path $PromptFile)) { throw ('找不到 prompt 文件: ' + $PromptFile) }
  $Prompt = [System.IO.File]::ReadAllText($PromptFile, [Text.Encoding]::UTF8).Trim()
}
if (-not $Prompt) { throw 'prompt 是空的' }

# ---- 自画像模式：先套「外貌规格 v3」的标准描述（外观\self-portrait-prompt.txt）----
$selfP = Join-Path $root '外观\self-portrait-prompt.txt'
$isSelf = $Self.IsPresent
if (-not $isSelf -and $Prompt -match '画(你|你自己|自己|个你|一张你)|自画像|你的样子|你本人|长什么样') { $isSelf = $true }
if ($isSelf -and (Test-Path $selfP) -and ($Prompt -notmatch '鲸鱼鳍')) {
  $canon = [System.IO.File]::ReadAllText($selfP, [Text.Encoding]::UTF8).Trim()
  if ($canon) { $Prompt = $canon + '。画面主题：' + $Prompt; Write-Output 'SELF-PROMPT 已套用外貌规格 v3' }
}

if (-not (Test-Path $keyFile)) { throw '没有 vision-key.txt' }
$key = (Get-Content $keyFile -Raw -Encoding UTF8).Trim()
if (-not $OutFile) {
  $dir = Join-Path $root 'generated'
  if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  $OutFile = Join-Path $dir ('yutu-img-' + [guid]::NewGuid().ToString('N').Substring(0, 10) + '.png')
}

$models = if ($Model -eq 'auto') { @('cogview-4', 'cogview-3-flash') } else { @($Model) }
$lastErr = ''
foreach ($m in $models) {
  try {
    $bp = @{ model = $m; prompt = $Prompt; size = $Size }
    if ($Ref -and (Test-Path $Ref)) {
      $b64 = [Convert]::ToBase64String([System.IO.File]::ReadAllBytes((Resolve-Path $Ref).Path))
      $bp['image'] = $b64
      Write-Output ('REF-IMAGE 已带上参考图：' + (Split-Path $Ref -Leaf))
    }
    $body = $bp | ConvertTo-Json -Depth 5
    $r = Invoke-RestMethod -Uri $api -Method Post -Headers @{ Authorization = "Bearer $key"; 'Content-Type' = 'application/json' } -Body ([Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 120
    if (-not $r.data -or -not $r.data[0].url) { throw '返回里没有图片地址' }
    $u = $r.data[0].url
    Invoke-WebRequest -Uri $u -OutFile $OutFile -TimeoutSec 90 -UseBasicParsing
    # 裁掉右下角的 AI生成 水印
    $py = 'D:\Python315\python.exe'
    $crop = 'D:\dsh-pet-tools\crop-watermark.py'
    if ((Test-Path $py) -and (Test-Path $crop)) {
      try { & $py $crop $OutFile $OutFile 2>&1 | Out-Null } catch { }
    }
    $fileLen = (Get-Item $OutFile).Length
    if ($fileLen -lt 3000) { throw ("图片太小(" + $fileLen + " B)，可能没生成成功") }
    Write-Output ("OK $m|" + $OutFile + '|' + $fileLen)
    exit 0
  } catch {
    $lastErr = "[$m] " + $_.Exception.Message
    if ($_.ErrorDetails.Message) { $lastErr += ' | ' + $_.ErrorDetails.Message }
  }
}
throw ('生图失败：' + $lastErr)
