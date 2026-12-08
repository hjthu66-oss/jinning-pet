param(
  [string]$Path,
  [string[]]$Paths = @(),
  [string]$Prompt = '用两三句话描述这张图：画面里是什么、有什么文字、整体是什么场景。'
)

# vision.ps1 -- 真看图（智谱 glm-4v）
#
# 需要：D:\dsh-pet-tools\vision-key.txt 里放智谱的 API Key
# 用法：powershell -File vision.ps1 -Path 图片路径
#       多图模式（视频帧合成理解）：-Paths 帧1,帧2,帧3 -Prompt 综合提示词
# 输出：一段中文描述（失败时输出空）
$ErrorActionPreference = 'Stop'
$d = $PSScriptRoot
$keyP = Join-Path $d 'vision-key.txt'
$cfgP = Join-Path $d 'vision-config.json'

$files = @()
if ($Paths.Count -gt 0) { $files = @($Paths | Where-Object { $_ }) } elseif ($Path) { $files = @($Path) }
$files = @($files | Where-Object { Test-Path $_ })
if (-not (Test-Path $keyP)) { Write-Output ''; exit 2 }
$key = ([System.IO.File]::ReadAllText($keyP, [System.Text.Encoding]::UTF8)).Trim()
if (-not $key) { Write-Output ''; exit 2 }
if ($files.Count -eq 0) { Write-Output ''; exit 1 }

# 配置（可改模型）
$model = 'glm-4v-plus'   # 2026-11-08 升级：手写/公式/表格明显更准（flash 会把'求证'编成别的）
if ($env:YUTU_VISION_MODEL) { $model = [string]$env:YUTU_VISION_MODEL }
# 按任务分档：要读字/读题/读数字/看表格 → plus（准）；只是看画面 → flash（免费、快）
if (-not $env:YUTU_VISION_MODEL -and (($Prompt -match '抄|原文|题|数字|表格|读|识别|多少|几') -or $files.Count -gt 1)) { $model = 'glm-4v-plus' }
elseif (-not $env:YUTU_VISION_MODEL) { $model = 'glm-4v-flash' }
$apiUrl = 'https://open.bigmodel.cn/api/paas/v4/chat/completions'
if (Test-Path $cfgP) {
  try {
    $c = [System.IO.File]::ReadAllText($cfgP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    if ($c.model) { $model = [string]$c.model }
    if ($c.baseUrl) { $apiUrl = [string]$c.baseUrl }
  } catch { }
}

# 逐图预处理+转 base64：接口不收 GIF（400 图片格式错误）→ 抽第一帧转 PNG；
# 图太大先缩到最长边 1600（既稳又省 token）；超 4MB 单图跳过（接口限制）
$imgUrls = @()   # @{mime; b64}
$tmpAll = @()
foreach ($f in $files) {
  $full = (Resolve-Path $f).Path
  $ext = [System.IO.Path]::GetExtension($full).ToLower()
  try {
    $needConv = ($ext -eq '.gif')
    $needSmall = ((Get-Item $full).Length -gt 3.5MB)
    if ($needConv -or $needSmall) {
      Add-Type -AssemblyName System.Drawing
      $im = [System.Drawing.Image]::FromFile($full)
      $ratio = [Math]::Min(1.0, [Math]::Min(1600.0 / $im.Width, 1600.0 / $im.Height))
      $w2 = [int]($im.Width * $ratio); if ($w2 -lt 1) { $w2 = 1 }
      $h2 = [int]($im.Height * $ratio); if ($h2 -lt 1) { $h2 = 1 }
      $bp2 = New-Object System.Drawing.Bitmap($w2, $h2)
      $gb2 = [System.Drawing.Graphics]::FromImage($bp2)
      $gb2.DrawImage($im, 0, 0, $w2, $h2)
      $tmpVis = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), ('vis-' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.png'))
      $bp2.Save($tmpVis, [System.Drawing.Imaging.ImageFormat]::Png)
      $gb2.Dispose(); $bp2.Dispose(); $im.Dispose()
      $full = $tmpVis
      $ext = '.png'
      $tmpAll += $tmpVis
    }
  } catch { }

  $mime = switch ($ext) {
    '.png' { 'image/png' }
    '.gif' { 'image/gif' }
    '.webp' { 'image/webp' }
    default { 'image/jpeg' }
  }
  $bytes = [System.IO.File]::ReadAllBytes($full)
  if ($bytes.Length -gt 4MB) { continue }
  $imgUrls += @{ mime = $mime; b64 = [Convert]::ToBase64String($bytes) }
}
if ($imgUrls.Count -eq 0) {
  foreach ($t in $tmpAll) { Remove-Item $t -Force -ErrorAction SilentlyContinue }
  Write-Output ''
  exit 3
}

# 智谱认两种写法：带 data: 前缀，或纯 base64
# （早先写的 "image/png;base64,..." 会被拒：400 图片输入格式/解析错误）
$errP = Join-Path $d 'vision-error.txt'
$lastErr = ''

foreach ($style in @('data', 'plain')) {
  $imgParts = @()
  foreach ($im2 in $imgUrls) {
    $u = if ($style -eq 'data') { 'data:' + $im2.mime + ';base64,' + $im2.b64 } else { [string]$im2.b64 }
    $imgParts += @{ type = 'image_url'; image_url = @{ url = $u } }
  }
  $body = @{
    model = $model
    messages = @(
      @{ role = 'system'; content = '你是看图助手，只如实转写和描述图中真实存在的内容：有文字就照抄原文（保留题号、数字、公式符号），看不清就说“看不清”，绝对不要猜测、补全或编造。' },
      @{
      role = 'user'
      content = (@(@{ type = 'text'; text = $Prompt }) + $imgParts)
    })
    max_tokens = 900
    temperature = 0.7
  } | ConvertTo-Json -Depth 12 -Compress

  $json = [System.Text.Encoding]::UTF8.GetBytes($body)
  try {
    $req = [System.Net.WebRequest]::Create($apiUrl)
    $req.Proxy = $null
    $req.Method = 'POST'
    $req.ContentType = 'application/json; charset=utf-8'
    $req.Headers.Add('Authorization', 'Bearer ' + $key)
    $req.Timeout = 60000
    $req.ReadWriteTimeout = 60000
    $req.ContentLength = $json.Length
    $s = $req.GetRequestStream()
    $s.Write($json, 0, $json.Length)
    $s.Close()
    $resp = $req.GetResponse()
    $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
    $respText = $sr.ReadToEnd()
    $sr.Close(); $resp.Close()

    $obj = $respText | ConvertFrom-Json
    $out = [string]$obj.choices[0].message.content
    $out = ($out -replace '\s+', ' ').Trim()
    if ($out) {
      try { Remove-Item $errP -Force -ErrorAction SilentlyContinue } catch { }
      foreach ($t in $tmpAll) { Remove-Item $t -Force -ErrorAction SilentlyContinue }
      Write-Output $out
      exit 0
    }
    $lastErr = '接口回了空内容'
  } catch {
    $lastErr = $_.Exception.Message
    try {
      $ex2 = $_.Exception
      # PS 把方法调用包了一层，真正的 WebException 在 InnerException 里
      if ($ex2 -is [System.Management.Automation.MethodInvocationException] -and $ex2.InnerException) { $ex2 = $ex2.InnerException }
      $r2 = $ex2.Response
      if ($r2) {
        $sr2 = New-Object System.IO.StreamReader($r2.GetResponseStream(), [System.Text.Encoding]::UTF8)
        $lastErr = ('HTTP ' + [int]$r2.StatusCode + ' ' + $sr2.ReadToEnd())
      }
    } catch { }
    # Key/权限问题换写法也没用，直接停
    if ($lastErr -match '401|403|auth|api key|令牌|鉴权|余额') { break }
  }
}

# 失败原因记下来，别静默（tools-b 的看工具会把它念出来）
try {
  $msg = (Get-Date -Format 'MM-dd HH:mm:ss') + ' 看图失败: ' + $lastErr + "`r`n"
  [System.IO.File]::AppendAllText($errP, $msg, (New-Object System.Text.UTF8Encoding($false)))
} catch { }
foreach ($t in $tmpAll) { Remove-Item $t -Force -ErrorAction SilentlyContinue }
Write-Output ''
exit 4
