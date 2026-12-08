# 堇宁写小说（写作模式）：带人设 + 写作规则，不走聊天出口消毒。
# 用法: powershell -File pet-write.ps1 -Title "奶茶店" -Premise "..." -Chars 700 [-OutFile x]
param(
  [string]$Title = '无题',
  [string]$Premise = '',
  [int]$Chars = 700,
  [string]$OutFile = '',
  [string]$Model = 'deepseek-chat'
)
$ErrorActionPreference = 'Stop'
$root = 'D:\dsh-pet-tools'
$key = (Get-Content (Join-Path $root 'deepseek-key.txt') -Raw -Encoding UTF8).Trim()
$persona = ''
$pp = Join-Path $root 'persona-base.txt'
if (Test-Path $pp) { $persona = [IO.File]::ReadAllText($pp, [Text.Encoding]::UTF8) }
if ($persona.Length -gt 6000) { $persona = $persona.Substring(0, 6000) }

$sysLines = @(
  '你叫堇宁（以前叫鱼图），二十岁上下，说话口语、短句、不端着。现在是你的写作时间，不是聊天。',
  '写作规则：',
  '1) 直接写正文，不解释、不加标题、不写「以下是」。',
  '2) 第三人称或第一人称都行，选一个用到底。',
  '3) 要有具体的动作、物件、声音、气味；不要空泛抒情，不要排比，不要堆砌「仿佛」「宛如」。',
  '4) 写一个完整的小场景或一章：有起、有一次转折、有一个收得住（不解释、不总结）的结尾。',
  '5) 对话要像真人说话，短、有停顿、可以没头没尾。',
  '6) 不出现「AI」「模型」「提示词」这类词；不写括号里的心理旁白。',
  '7) 只输出正文。'
)
$sys = $sysLines -join "`n"
if ($persona) { $sys = $sys + "`n`n（你的人设，写作时的语气从这儿来）`n" + $persona }

$user = '写一篇短篇，' + $Chars + ' 字左右。题目：《' + $Title + '》。'
if ($Premise.Trim()) { $user = $user + "`n梗概：" + $Premise.Trim() }

$body = @{
  model = $Model
  messages = @(
    @{ role = 'system'; content = $sys },
    @{ role = 'user'; content = $user }
  )
  max_tokens = [Math]::Max(1200, [int]($Chars * 2.2))
  temperature = 0.95
} | ConvertTo-Json -Depth 8 -Compress

$wr = Invoke-WebRequest -Uri 'https://api.deepseek.com/chat/completions' -Method Post -Headers @{ Authorization = ('Bearer ' + $key); 'Content-Type' = 'application/json' } -Body ([Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 240 -UseBasicParsing
$jsonText = [Text.Encoding]::UTF8.GetString($wr.RawContentStream.ToArray())
$resp = $jsonText | ConvertFrom-Json
$text = [string]$resp.choices[0].message.content
$text = ($text -replace "`r", '').Trim()
if (-not $text) { Write-Error '模型没返回正文'; exit 3 }

$stamp = Get-Date -Format 'yyyy-MM-dd HH:mm'
$stP = Join-Path $root 'memory-story.md'
$idxP = Join-Path $root 'state\story-index.json'
$chap = 1
try {
  if (Test-Path $idxP) {
    $idx = [IO.File]::ReadAllText($idxP, [Text.Encoding]::UTF8) | ConvertFrom-Json
    if ([string]$idx.title -eq $Title) { $chap = [int]$idx.chapter + 1 }
  }
} catch { }
$head = '## ' + $stamp + ' 《' + $Title + '》第' + $chap + '章（' + $text.Length + ' 字）'
[System.IO.File]::AppendAllText($stP, ($head + "`r`n" + $text + "`r`n`r`n"), (New-Object System.Text.UTF8Encoding($false)))
try {
  $idxOut = @{ title = $Title; chapter = $chap; updated = $stamp; chars = $text.Length } | ConvertTo-Json -Compress
  [IO.File]::WriteAllText($idxP, $idxOut, [Text.UTF8Encoding]::new($false))
} catch { }
if ($OutFile) { [IO.File]::WriteAllText($OutFile, $text, [Text.UTF8Encoding]::new($false)) }
"写好了：《$Title》第${chap}章，$($text.Length) 字，已存 memory-story.md"
$text
