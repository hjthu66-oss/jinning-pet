param(
  [string]$Kind = 'sticker',
  [string]$File = '',
  [string]$Query = '',
  [string]$ChatKey = 'private',
  [string]$Target = '',
  [string]$Desc = '',
  [int]$MaxDaily = 30,
  [int]$CooldownSec = 15
)
$ErrorActionPreference = 'Stop'
$d = 'D:\dsh-pet-tools'

function Out-Json([hashtable]$h) { (ConvertTo-Json -InputObject $h -Compress -Depth 4) }

function Receipt([bool]$ok, [string]$reason, [string]$msgid, [string]$picked, [string]$kind2) {
  try {
    $o = [ordered]@{ ts = [DateTimeOffset]::Now.ToUnixTimeMilliseconds(); kind = $kind2; chat = $ChatKey; ok = $ok; sent = $ok; msgid = $msgid; reason = $reason; file = $picked }
    $line = (ConvertTo-Json -InputObject $o -Compress -Depth 4)
    [System.IO.File]::AppendAllText((Join-Path $d 'state\qq-send-receipts.jsonl'), ($line + "`n"), (New-Object System.Text.UTF8Encoding($false)))
  } catch { }
}

try {
  $cfg = Get-Content (Join-Path $d 'qq-config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
  $base = 'http://' + $cfg.host + ':' + $cfg.port
  $hdr = @{ Authorization = ('Bearer ' + $cfg.token) }

  function Resolve-Target() {
    if ($ChatKey -match '^g(\d+)$') { return @{ isGroup = $true; id = $matches[1] } }
    if ($ChatKey -match '^private-(\d+)$') { return @{ isGroup = $false; id = $matches[1] } }
    if ($Target) { return @{ isGroup = $false; id = $Target } }
    return @{ isGroup = $false; id = [string]($cfg.targets[0]) }
  }

  function Send-CQ([string]$cq) {
    $t = Resolve-Target
    if ($t.isGroup) {
      $u = $base + '/send_group_msg'
      $body = @{ group_id = [int64]$t.id; message = $cq }
    } else {
      $u = $base + '/send_private_msg'
      $body = @{ user_id = [int64]$t.id; message = $cq }
    }
    $json = ($body | ConvertTo-Json -Compress)
    $r = Invoke-RestMethod -Uri $u -Method Post -Headers $hdr -ContentType 'application/json; charset=utf-8' -Body $json -TimeoutSec 40
    if ($r.status -eq 'ok') { return [string]$r.data.message_id }
    return ''
  }

  $stkQuotaP = Join-Path $d 'state\sticker-quota.json'
  $stkLastP = Join-Path $d 'state\last-sticker.txt'
  $stkRecentP = Join-Path $d 'state\sticker-recent.json'
  $today = (Get-Date).ToString('yyyy-MM-dd')
  $sentToday = 0
  if (Test-Path $stkQuotaP) {
    try {
      $q = Get-Content $stkQuotaP -Raw -Encoding UTF8 | ConvertFrom-Json
      if ([string]$q.date -eq $today) { $sentToday = [int]$q.sent }
    } catch { }
  }

  if ($Kind -eq 'text') {
    if (-not $Desc) { Out-Json @{ ok = $false; sent = $false; reason = 'empty_text' }; exit 0 }
    $mid = Send-CQ $Desc
    if ($mid) { Receipt $true '' $mid '' 'text'; Out-Json @{ ok = $true; sent = $true; msgid = $mid; kind = 'text' } }
    else { Receipt $false 'send_failed' '' '' 'text'; Out-Json @{ ok = $false; sent = $false; reason = 'send_failed' } }
    exit 0
  }

  if ($sentToday -ge $MaxDaily) {
    Receipt $false 'daily_cap' '' '' $Kind
    Out-Json @{ ok = $false; sent = $false; reason = 'daily_cap'; sentToday = $sentToday; max = $MaxDaily }
    exit 0
  }

  if (Test-Path $stkLastP) {
    try {
      $parts = (Get-Content $stkLastP -Raw -Encoding UTF8) -split '\|'
      if ($parts.Count -ge 2) {
        $age = ([DateTimeOffset]::Now.ToUnixTimeMilliseconds() - [long]$parts[1]) / 1000
        if ($age -lt $CooldownSec) {
          Receipt $false 'cooldown' '' '' $Kind
          Out-Json @{ ok = $false; sent = $false; reason = 'cooldown'; waitSec = [int]($CooldownSec - $age) }
          exit 0
        }
      }
    } catch { }
  }

  $img = ''
  $dsc = ''
  if ($Kind -eq 'image') {
    if (-not $File -or -not (Test-Path -LiteralPath $File)) {
      Receipt $false 'no_file' '' '' 'image'
      Out-Json @{ ok = $false; sent = $false; reason = 'no_file' }
      exit 0
    }
    $img = (Resolve-Path -LiteralPath $File).Path
    $dsc = $Desc
  } else {
    $selfDir = Join-Path $d '外观\表情包-自制'
    $emo = [ordered]@{
      '开心' = '开心|高兴|好耶|太好了|不错|厉害|真棒|赞|耶'
      '大笑' = '大笑|笑死|乐死|哈哈|乐了|好玩'
      '无语' = '无语|服了|麻了|尴尬|无奈|绷不住|流汗'
      '害羞' = '害羞|脸红|喜欢|心动|夸|撩'
      '生气' = '生气|气死|可恶|恼|怒|哼'
      '困'   = '困|睡|累|熬夜|哈欠'
      '惊讶' = '惊讶|不会吧|真的假的|震惊|好家伙'
      '委屈' = '委屈|难过|伤心|想哭|可怜|呜呜'
      '得意' = '得意|哼哼|骄傲|赢了|看我的|小case'
      '哭'   = '哭|泪目|破防|眼泪'
      '偷笑' = '偷笑|嘿嘿|嘻嘻|憋笑|坏笑'
      '震惊' = '震惊|离谱|绝了|炸裂|天哪|我靠'
      '疑惑' = '疑惑|纳闷|搞不懂|看不懂|啥情况|什么意思'
      '睡'   = '先睡了|睡了|补觉|秒睡|困死'
    }
    $q = $Query
    if ($q -and $q -ne '1' -and (Test-Path $selfDir)) {
      foreach ($k in $emo.Keys) {
        if ($q -match $emo[$k]) {
          $cand = Join-Path $selfDir ('表情包-' + $k + '.png')
          if (Test-Path -LiteralPath $cand) { $img = $cand; $dsc = $k; break }
        }
      }
    }
    if (-not $img -and (Test-Path $selfDir)) {
      $all = @(Get-ChildItem $selfDir -Filter '表情包-*.png' -File)
      if ($all.Count -gt 0) {
        $one = $all[(Get-Random -Maximum $all.Count)]
        $img = $one.FullName
        $dsc = ([System.IO.Path]::GetFileNameWithoutExtension($one.Name)) -replace '^表情包-', ''
      }
    }
    if (-not $img) {
      Receipt $false 'no_sticker' '' '' 'sticker'
      Out-Json @{ ok = $false; sent = $false; reason = 'no_sticker' }
      exit 0
    }
  }

  $uri = 'file:///' + ($img -replace '\\', '/')
  $mid = Send-CQ ('[CQ:image,file=' + $uri + ']')
  if (-not $mid) {
    Receipt $false 'send_failed' '' $img $Kind
    Out-Json @{ ok = $false; sent = $false; reason = 'send_failed'; file = $img }
    exit 0
  }

  $sentToday = $sentToday + 1
  try { [System.IO.File]::WriteAllText($stkQuotaP, ('{"date":"' + $today + '","sent":' + $sentToday + '}'), (New-Object System.Text.UTF8Encoding($false))) } catch { }
  try { [System.IO.File]::WriteAllText($stkLastP, ($dsc + '|' + [DateTimeOffset]::Now.ToUnixTimeMilliseconds()), (New-Object System.Text.UTF8Encoding($false))) } catch { }
  try {
    $recent = @()
    if (Test-Path $stkRecentP) { $recent = @(Get-Content $stkRecentP -Raw -Encoding UTF8 | ConvertFrom-Json) }
    $recent = @(@($img) + @($recent) | Select-Object -First 6)
    [System.IO.File]::WriteAllText($stkRecentP, (ConvertTo-Json -InputObject @($recent) -Depth 3), (New-Object System.Text.UTF8Encoding($false)))
  } catch { }

  Receipt $true '' $mid $img $Kind
  Out-Json @{ ok = $true; sent = $true; msgid = $mid; kind = $Kind; file = $img; desc = $dsc; sentToday = $sentToday; max = $MaxDaily }
  exit 0
} catch {
  $msg = $_.Exception.Message
  try { Receipt $false ('exception: ' + $msg) '' '' $Kind } catch { }
  Out-Json @{ ok = $false; sent = $false; reason = ('exception: ' + $msg) }
  exit 0
}
