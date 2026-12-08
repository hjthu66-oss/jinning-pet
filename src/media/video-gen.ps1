param(
  [string]$Prompt = '',
  [string]$PromptFile = '',
  [string]$OutFile = '',
  [string]$Model = 'cogvideox-2',
  [string]$Image = ''
)
$ErrorActionPreference = 'Stop'
$root = 'D:\dsh-pet-tools'
$key = (Get-Content (Join-Path $root 'vision-key.txt') -Raw -Encoding UTF8).Trim()
if (-not $Prompt -and $PromptFile) { $Prompt = [IO.File]::ReadAllText($PromptFile, [Text.Encoding]::UTF8).Trim() }
if (-not $Prompt) { throw 'prompt 是空的' }
if (-not $OutFile) {
  $dir = Join-Path $root 'generated'
  if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  $OutFile = Join-Path $dir ('yutu-video-' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.mp4')
}
$base = 'https://open.bigmodel.cn/api/paas/v4'
$h = @{ Authorization = "Bearer $key"; 'Content-Type' = 'application/json' }
$body = @{ model = $Model; prompt = $Prompt }
if ($Image) { $body.image_url = @{ url = $Image } }
$json = ($body | ConvertTo-Json -Depth 6)
$resp = Invoke-RestMethod -Uri "$base/videos/generations" -Method Post -Headers $h -Body ([Text.Encoding]::UTF8.GetBytes($json)) -TimeoutSec 90
$id = $resp.id
if (-not $id) { throw ('没有拿到任务 id：' + ($resp | ConvertTo-Json -Compress)) }
Write-Output ('task ' + $id)
for ($i = 0; $i -lt 60; $i++) {
  Start-Sleep -Seconds 5
  $r = Invoke-RestMethod -Uri "$base/async-result/$id" -Headers @{ Authorization = "Bearer $key" } -TimeoutSec 60
  $st = [string]$r.task_status
  if ($st -eq 'SUCCESS') {
    $url = $r.video_result[0].url
    Invoke-WebRequest -Uri $url -OutFile $OutFile -TimeoutSec 180 -UseBasicParsing
    Write-Output $OutFile
    exit 0
  }
  if ($st -eq 'FAIL') { throw ('生成失败：' + ($r | ConvertTo-Json -Compress -Depth 5)) }
}
throw '超时（5 分钟还没好）'