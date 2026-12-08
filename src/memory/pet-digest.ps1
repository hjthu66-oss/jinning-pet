param(
  [switch]$Force
)

# pet-digest.ps1 -- 把最近一天的对话蒸馏成"长期记忆"
#
# 每天跑一次：读聊天记录 → 让模型挑出值得长期记住的事 → 追加到 memory-digest.md
# 她的脑子会带着这份摘要，所以不会"聊过就忘"
$ErrorActionPreference = 'Stop'
$d = $PSScriptRoot
$digP = Join-Path $d 'memory-digest.md'
$histP = Join-Path $d 'brain-history.json'
$logP = Join-Path $d 'brain-log.txt'
$keyP = Join-Path $d 'deepseek-key.txt'
$cfgP = Join-Path $d 'brain-config.json'

$key = ''
if (Test-Path $keyP) { $key = ([System.IO.File]::ReadAllText($keyP, [System.Text.Encoding]::UTF8)).Trim() }
if (-not $key) { Write-Host '没有 API Key'; exit 1 }

$model = 'deepseek-chat'
if (Test-Path $cfgP) {
  try { $c = [System.IO.File]::ReadAllText($cfgP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json; if ($c.model) { $model = [string]$c.model } } catch { }
}

# 取最近的对话
$text = ''
if (Test-Path $histP) {
  try {
    $h = [System.IO.File]::ReadAllText($histP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    $arr = @($h)
    $text = (($arr | Select-Object -Last 200) | ForEach-Object { ('[' + $_.role + '] ' + ([string]$_.content -replace '\s+', ' ')) }) -join "`n"
  } catch { }
}
if (-not $text.Trim()) { Write-Host '没有可蒸馏的对话'; exit 0 }
if ($text.Length -gt 20000) { $text = $text.Substring($text.Length - 20000) }

$prompt = @"
下面是我（一个 QQ 桌宠）最近和主人图图、还有群里的人的对话记录。请你替我提取"值得长期记住的事"，写成给未来的我看的笔记。

要求：
- 只记真正重要、以后会有用的：主人说过的重要偏好/计划/正在做的事、重要的人和关系、答应过的事、学到的东西、犯过的错。
- 不要记寒暄、不要记重复的玩笑、不要记一次性的闲聊。
- 每条一行，以 "- " 开头，不超过 12 条。如果确实没有值得记的，只输出"（无）"。
- 用第一人称（"图图喜欢…""我答应过…"），不要写日期。

对话记录：
$text
"@

$body = @{
  model = $model
  messages = @(@{ role = 'system'; content = '你是一个帮人整理长期记忆的助手，只输出笔记条目。' }, @{ role = 'user'; content = $prompt })
  max_tokens = 600
  temperature = 0.3
} | ConvertTo-Json -Depth 8 -Compress

$bytes = [System.Text.Encoding]::UTF8.GetBytes($body)
$req = [System.Net.WebRequest]::Create('https://api.deepseek.com/chat/completions')
$req.Proxy = $null
$req.Method = 'POST'
$req.ContentType = 'application/json; charset=utf-8'
$req.Headers.Add('Authorization', 'Bearer ' + $key)
$req.Timeout = 90000
$req.ContentLength = $bytes.Length
$s = $req.GetRequestStream(); $s.Write($bytes, 0, $bytes.Length); $s.Close()
$resp = $req.GetResponse()
$sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
$respText = $sr.ReadToEnd(); $sr.Close(); $resp.Close()
$obj = $respText | ConvertFrom-Json
$out = [string]$obj.choices[0].message.content

if (-not $out.Trim() -or $out -match '^（无）$') { Write-Host '这轮没什么值得记的'; exit 0 }

# 去重后追加：已经记过的条目不再写第二遍
# ---- 写进结构化记忆库（memory-store.ps1）----
# 事实只追加，digest 由 facts 重建；被取代的旧版本进 memory-archive.md（不丢历史）
$storeP = Join-Path $d 'memory-store.ps1'
if (-not (Test-Path $storeP)) { Write-Host '缺 memory-store.ps1'; exit 1 }
. $storeP

# 这些绝不许进她的记忆：别的机器人的配置、已经过时的自我认知
$blacklist = @('AstrBot', 'astrbot', 'OneBot', 'ws 地址', '搭建流程', '扫码登小号',
               '打不开图片', '看不了图片', '看不到图', '让对方说内容', '让他用文字')

$added = 0
foreach ($ln in ($out -split "`r`n")) {
  $t = $ln.Trim()
  if (-not $t -or $t -notmatch '^-') { continue }
  $blocked = $false
  foreach ($bl in $blacklist) { if ($t -match [regex]::Escape($bl)) { $blocked = $true; break } }
  if ($blocked) { continue }

  # 已经有同样的事实（或高度相似）就不再写
  $dup = $false
  foreach ($f in @(Read-Facts)) {
    $a = ([string]$f.text) -replace '^-\s*', ''
    $c = $t -replace '^-\s*', ''
    if ($a -eq $c) { $dup = $true; break }
    if ($a.Length -gt 6 -and $c.Length -gt 6 -and ($a.StartsWith($c.Substring(0, [Math]::Min(8, $c.Length))) -or $c.StartsWith($a.Substring(0, [Math]::Min(8, $a.Length))))) { $dup = $true; break }
  }
  if ($dup) { continue }

  Add-Fact $t '' 'digest'
  $added++
}
if ($added -gt 0) {
  Rebuild
  Write-Host ('长期记忆：新增 ' + $added + ' 条事实')
} else {
  Write-Host '长期记忆：这轮没有新事实'
}