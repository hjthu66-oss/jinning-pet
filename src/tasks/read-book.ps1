# 鱼图读书：每天读几段书，用她自己的口吻写几句笔记；笔记注入提示词，让她知道自己读过书。
# 2026-11-06 加。2026-11-12 改：多书书架（books\shelf.json）+ 读完自动换下一本 + 「猜后面」和下次印证（为了看明白看懂）。
# 用法: powershell -File read-book.ps1 [-Chars 10000] [-DryRun]
param(
  [int]$Chars = 10000,
  [switch]$DryRun
)
$ErrorActionPreference = 'Stop'
$root = 'D:\dsh-pet-tools'
$booksDir = Join-Path $root 'books'
$stateDir = Join-Path $root 'state'
if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Path $stateDir -Force | Out-Null }
$stateFile = Join-Path $stateDir 'reading.json'
$notesFile = Join-Path $root 'memory-reading.md'
$logFile = Join-Path $root 'read-log.txt'

function Say([string]$m) {
  $line = '[' + (Get-Date -Format 'MM-dd HH:mm:ss') + '] ' + $m
  Add-Content -Path $logFile -Value $line -Encoding UTF8
}

# ---- 书架：books\shelf.json 里按顺序读；缺文件就退回到单本 ----
$shelf = @()
$shelfFile = Join-Path $booksDir 'shelf.json'
if (Test-Path $shelfFile) {
  try {
    $cfg = [IO.File]::ReadAllText($shelfFile, [Text.Encoding]::UTF8) | ConvertFrom-Json
    $shelf = @($cfg.books)
  } catch { Say ('书架读不出来，用单本：' + $_.Exception.Message) }
}
if ($shelf.Count -eq 0) { $shelf = @([pscustomobject]@{ file = '朝花夕拾.txt'; title = '朝花夕拾' }) }

function Get-BookText([string]$file) {
  $p = Join-Path $booksDir $file
  if (-not (Test-Path $p)) { return $null }
  $x = [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8)
  $x = $x -replace "`r", ''
  $x = [regex]::Replace($x, '(?m)^\s*(Produced by|Transcribed from|Updated editions|Character set)[^\n]*\n', '')
  return $x
}

# ---- 进度（2026-11-14 改：每本书各记各的页码，换书不丢进度；支持还没文件的占位书）----
$st = @{ book = ''; title = ''; pos = 0; updated = ''; done = @(); lastGuess = ''; positions = @{} }
if (Test-Path $stateFile) {
  try {
    $j = [IO.File]::ReadAllText($stateFile, [Text.Encoding]::UTF8) | ConvertFrom-Json
    $st.book = [string]$j.book
    $st.title = [string]$j.title
    $st.pos = [int]$j.pos
    $st.updated = [string]$j.updated
    if ($j.done) { $st.done = @($j.done) }
    if ($j.lastGuess) { $st.lastGuess = [string]$j.lastGuess }
    if ($j.positions) {
      foreach ($pp in $j.positions.PSObject.Properties) { $st.positions[$pp.Name] = [int]$pp.Value }
    }
  } catch { Say ('读进度读不出来，从第一本开头读：' + $_.Exception.Message) }
}

function Get-BookStartPos([string]$file) {
  if ($st.positions -and $st.positions.ContainsKey($file)) { return [int]$st.positions[$file] }
  if ($st.book -eq $file) { return [int]$st.pos }
  return 0
}

function Find-ReadableBook {
  foreach ($b in $shelf) {
    if (@($st.done) -contains [string]$b.title) { continue }
    $bp = Join-Path $booksDir ([string]$b.file)
    if (-not (Test-Path $bp)) { Say ('跳过（书文件还没到）：' + [string]$b.title + ' → ' + [string]$b.file); continue }
    return $b
  }
  return $null
}

if (-not $st.book) {
  $first = Find-ReadableBook
  if ($null -eq $first) { Say '书架上没有可读的文件'; exit 2 }
  $st.book = [string]$first.file
  $st.title = [string]$first.title
  $st.pos = Get-BookStartPos $st.book
}
if (-not (Test-Path (Join-Path $booksDir $st.book))) {
  $alt = Find-ReadableBook
  if ($null -eq $alt) { Say ('没找到书: ' + $st.book); exit 2 }
  Say ('当前这本书的文件不在，改读：' + [string]$alt.title)
  $st.book = [string]$alt.file
  $st.title = [string]$alt.title
  $st.pos = Get-BookStartPos $st.book
}

$text = Get-BookText $st.book
if ($null -eq $text) { Say ('没找到书: ' + $st.book); exit 2 }

# ---- 这本读完了 → 记页码、标完成、换下一个有文件的 ----
$switched = 0
while ($st.pos -ge $text.Length -and $switched -lt ($shelf.Count + 1)) {
  Say ('读完了：《' + $st.title + '》')
  if (@($st.done) -notcontains $st.title) { $st.done = @($st.done) + $st.title }
  $st.positions[[string]$st.book] = [int]$text.Length
  $next = Find-ReadableBook
  if ($null -eq $next) {
    Say '书架上的书都读完了（有文件的）'
    # 2026-12-07 改造：不再静默成功，留个标记供自检/日报报出来
    try { [IO.File]::WriteAllText((Join-Path $root 'state\reading-empty.flag'), ('书架读完了 ' + (Get-Date -Format 'yyyy-MM-dd HH:mm')), [Text.UTF8Encoding]::new($false)) } catch { }
    [IO.File]::WriteAllText($stateFile, ($st | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
    Write-Output '读完了'
    exit 0
  }
  Say ('换下一本：《' + [string]$next.title + '》')
  $st.book = [string]$next.file
  $st.title = [string]$next.title
  # 2026-12-07 修：先按文件名查进度，查不到就是 0（原来先赋值 st.book 会让 Get-BookStartPos 返回上一本的 pos）
  if ($st.positions -and $st.positions.ContainsKey([string]$st.book)) { $st.pos = [int]$st.positions[[string]$st.book] } else { $st.pos = 0 }
  $st.lastGuess = ''
  $text = Get-BookText $st.book
  $switched = $switched + 1
}

$pos = [int]$st.pos
$end = [Math]::Min($text.Length, $pos + $Chars)
if ($end -lt $text.Length) {
  $nl = $text.LastIndexOf("`n", $end)
  if ($nl -gt $pos + [int]($Chars * 0.6)) { $end = $nl }
}
$chunk = $text.Substring($pos, $end - $pos).Trim()
$chapMatch = [regex]::Match($chunk, '(?m)^\s{0,8}([\u4e00-\u9fa5]{2,12})\s*$')
$chap = if ($chapMatch.Success) { $chapMatch.Groups[1].Value } else { '' }

$key = (Get-Content (Join-Path $root 'deepseek-key.txt') -Raw -Encoding UTF8).Trim()
$api = 'https://api.deepseek.com/chat/completions'
$sys = '你是鱼图——一个住在群里的蓝发女孩，二十岁上下，说话口语、短句、不端着。' + [char]10 +
  '现在你在读一本书，读完一段，用你自己的话说说这一段。' + [char]10 +
  '要求：' + [char]10 +
  '1) 第一块写「读了什么」：70-110 字，把这一段讲了什么说清楚（谁、在哪、干了什么、为什么），至少一条具体的东西（人名/物件/动作/一句话），不许写成空泛概括。' + [char]10 +
  '2) 第二块写「想到什么」：60-120 字，你自己的感受或联想，可以联系你自己的生活，别写成读后感模板。' + [char]10 +
  '3) 第三块写「摘一句」：从原文里挑一句，20-40 字，原样抄，不要改字。' + [char]10 +
  '4) 第四块写「猜后面」：一句话，用「我猜……」说下一段大概会发生什么，要落到具体的人和事上。' + [char]10 +
  '5) 全部用简体中文；别用「本文」「作者」「文章」这种词，就说「他」「这段」。' + [char]10 +
  '只输出这四块，不要标题、不要解释；总共不超过 300 字。'
$user = '书名：' + $st.title + "`n这一段原文（" + $chunk.Length + ' 字）：' + "`n" + $chunk
if ($st.lastGuess) {
  $user = $user + "`n`n（上次读到这儿，你猜的是：「" + $st.lastGuess + "」。这次读的时候留意一下对没对上；对不上不用解释，顺手写进「想到什么」也行。）"
}

$body = @{
  model = 'deepseek-chat'
  messages = @(
    @{ role = 'system'; content = $sys },
    @{ role = 'user'; content = $user }
  )
  max_tokens = 900
  temperature = 0.95
} | ConvertTo-Json -Depth 8 -Compress

if ($DryRun) {
  Say ('干跑：书名=' + $st.title + ' pos=' + $pos + ' 段长=' + $chunk.Length + ' 章节=' + $chap + ' 上次猜=' + $st.lastGuess)
  '--- 段落开头 ---'
  $chunk.Substring(0, [Math]::Min(160, $chunk.Length))
  exit 0
}

# PS 5.1 的 Invoke-RestMethod 会把没有 charset 的响应按 Latin-1 解，中文会乱码：改成自己按 UTF-8 解
$wr = Invoke-WebRequest -Uri $api -Method Post -Headers @{ Authorization = ('Bearer ' + $key); 'Content-Type' = 'application/json' } -Body ([Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 180 -UseBasicParsing
$jsonText = [Text.Encoding]::UTF8.GetString($wr.RawContentStream.ToArray())
$resp = $jsonText | ConvertFrom-Json
$note = [string]$resp.choices[0].message.content
$note = ($note -replace "`r", '').Trim()
if ($note.Length -gt 460) { $note = $note.Substring(0, 460).Trim() + '…' }
if (-not $note) { Say '模型没返回内容'; exit 3 }

# 把「猜后面」抽出来，下次读书时回头印证
$guess = ''
$gm = [regex]::Match($note, '(?m)^\s*(?:猜后面|我猜)[：:…\.．\-\s]*(.+)$')
if ($gm.Success) {
  $guess = ($gm.Groups[1].Value -replace '\s+', ' ').Trim()
  if ($guess.Length -gt 80) { $guess = $guess.Substring(0, 80) }
}

$stamp = Get-Date -Format 'yyyy-MM-dd HH:mm'
$head = '## ' + $stamp + ' 《' + $st.title + '》' + $(if ($chap) { '·' + $chap } else { '' })
$entry = $head + "`n" + $note + "`n"
Add-Content -Path $notesFile -Value $entry -Encoding UTF8

# 2026-12-07 改造：留一条「最近在读」给提示词用（只留最近 20 条，滚动）
try {
  $lineM = [regex]::Match($note, '(?m)^\s*(?:摘一句|摘录)[：:]\s*(.+)$')
  $line = if ($lineM.Success) { $lineM.Groups[1].Value.Trim() } else { '' }
  if ($line.Length -gt 60) { $line = $line.Substring(0, 60) }
  $recP = Join-Path $root 'state\reading-recent.jsonl'
  $rec = ConvertTo-Json -InputObject @{ ts = $stamp; title = $st.title; chap = $chap; line = $line; gist = ($note -split "`n")[0] } -Compress
  Add-Content -Path $recP -Value $rec -Encoding UTF8
  $all = @(Get-Content $recP -Encoding UTF8 | Where-Object { $_.Trim() })
  if ($all.Count -gt 20) { [IO.File]::WriteAllLines($recP, $all[($all.Count-20)..($all.Count-1)], [Text.UTF8Encoding]::new($false)) }
} catch { Say ('写最近在读失败：' + $_.Exception.Message) }

$st.pos = $end
try { if (-not $st.positions) { $st.positions = @{} }; $st.positions[[string]$st.book] = [int]$end } catch { }
$st.updated = $stamp
$st.lastGuess = $guess
[IO.File]::WriteAllText($stateFile, ($st | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
Say ('读完一段：' + $st.title + ' ' + $chap + ' pos ' + $pos + '->' + $end + ' 笔记 ' + $note.Length + ' 字 猜[' + $guess + '] 用量 ' + $resp.usage.total_tokens + ' tokens')
$note
