# memes-learn.ps1 -- 每周从群聊里挖新梗，补进 memes-learned.txt（2026-11-06 建）
# 用法: powershell -File memes-learn.ps1 [-Quiet] [-MaxNew 6]
param([switch]$Quiet, [int]$MaxNew = 6)
$ErrorActionPreference = 'Continue'
$toolDir = 'D:\dsh-pet-tools'
$keyFile = Join-Path $toolDir 'deepseek-key.txt'
$outFile = Join-Path $toolDir 'memes-learned.txt'
$knownFile = Join-Path $toolDir 'memes-core.txt'
function Say($m) { if (-not $Quiet) { Write-Host ('[' + (Get-Date -Format 'HH:mm:ss') + '] ' + $m) } }

if (-not (Test-Path $keyFile)) { Say '没有 key，退出'; exit 1 }
$key = ([IO.File]::ReadAllText($keyFile, [Text.Encoding]::UTF8)).Trim()

# 1) 收集最近群聊（最多 400 行）
$lines = @()
foreach ($f in (Get-ChildItem $toolDir -Filter 'archive-g*-2026-*.jsonl' -ErrorAction SilentlyContinue | Where-Object { $_.Length -gt 3000 } | Sort-Object LastWriteTime -Descending | Select-Object -First 3)) {
  $tail = Get-Content $f.FullName -Tail 150 -Encoding UTF8
  foreach ($ln in $tail) {
    try {
      $o = $ln | ConvertFrom-Json
      $c = [string]$o.c
      if ($c -and $c.Length -ge 4 -and $c.Length -le 120) { $lines += $c }
    } catch { }
  }
}
if ($lines.Count -eq 0) { Say '没有群聊素材，退出'; exit 0 }
$sample = ($lines | Get-Random -Count ([Math]::Min(120, $lines.Count))) -join "`n"
if ($sample.Length -gt 6000) { $sample = $sample.Substring(0, 6000) }

# 2) 已知词（避免重复）
$known = ''
if (Test-Path $knownFile) { $known = ([IO.File]::ReadAllLines($knownFile, [Text.UTF8Encoding]::new($false)) | Where-Object { $_ -and -not $_.StartsWith('#') }) -join '；' }
if (Test-Path $outFile) { $known += '；' + (([IO.File]::ReadAllLines($outFile, [Text.UTF8Encoding]::new($false)) | Where-Object { $_ -and -not $_.StartsWith('#') }) -join '；') }

$prompt = @"
下面是一段真实的中文群聊。请挑出其中「网络梗 / 流行语 / 黑话 / 缩写」，只挑普通人不一定懂的，最多 $MaxNew 个。
已经收录的别重复：$known

群聊：
$sample

输出格式（每行一条，不要编号、不要解释）：
词 —— 一句话意思
如果没有任何值得新增的，就输出：无
"@

# 3) 调模型
$body = @{ model = 'deepseek-chat'; messages = @(@{ role = 'user'; content = $prompt }); temperature = 0.3; max_tokens = 300 } | ConvertTo-Json -Depth 8
$resp = $null
try {
  $web = Invoke-WebRequest -Uri 'https://api.deepseek.com/chat/completions' -Method Post -Headers @{ Authorization = ('Bearer ' + $key); 'Content-Type' = 'application/json' } -Body ([Text.Encoding]::UTF8.GetBytes($body)) -UseBasicParsing -TimeoutSec 120
  $resp = [Text.Encoding]::UTF8.GetString($web.RawContentStream.ToArray()) | ConvertFrom-Json
} catch { Say ('调用失败: ' + $_.Exception.Message); exit 1 }
$txt = [string]$resp.choices[0].message.content
Say ('模型产出: ' + ($txt -replace "`r?`n", ' / '))

# 4) 解析并追加
$added = 0
$now = Get-Date -Format 'yyyy-MM-dd HH:mm'
$buf = New-Object System.Text.StringBuilder
foreach ($ln in ($txt -split "`r?`n")) {
  $t = $ln.Trim()
  if (-not $t -or $t -eq '无') { continue }
  if ($t -notmatch '——') { continue }
  if ($t -match '跳过|非网络梗|不是梗|不算梗|非梗') { continue }
  $w = ($t -split '——')[0].Trim()
  if ($w.Length -lt 2 -or $w.Length -gt 12) { continue }
  if ($known -match [regex]::Escape($w)) { continue }
  [void]$buf.AppendLine(($t + '   # ' + $now))
  $added++
}
if ($added -eq 0) { Say '没有新梗'; exit 0 }
if (-not (Test-Path $outFile)) { [IO.File]::WriteAllText($outFile, "# 每周从群聊挖到的新梗（memes-learn.ps1 自动追加）`r`n", [Text.UTF8Encoding]::new($true)) }
$enc = [Text.UTF8Encoding]::new($false)
[IO.File]::AppendAllText($outFile, $buf.ToString(), $enc)
Say ('新增 ' + $added + ' 条 → ' + $outFile)