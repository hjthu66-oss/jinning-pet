# 自动学习：从她自己当天的日志里，找出失败/被纠正的地方，提炼成可复用的小经验
param(
  [string]$Mode = 'learn',
  [int]$MaxLessons = 2,
  [switch]$DryRun
)
$toolDir = 'D:\dsh-pet-tools'
if ($PSScriptRoot) { $toolDir = $PSScriptRoot }

function Say([string]$t) {
  try { [System.IO.File]::AppendAllText((Join-Path $toolDir 'learn-log.txt'), ((Get-Date -Format 'MM-dd HH:mm:ss') + '  ' + $t + "`r`n"), [System.Text.Encoding]::UTF8) } catch { }
}

function Get-ApiConf {
  $c = [System.IO.File]::ReadAllText((Join-Path $toolDir 'brain-config.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json
  $keyP = Join-Path $toolDir ([string]$c.keyFile)
  $key = ([System.IO.File]::ReadAllText($keyP, [System.Text.Encoding]::UTF8)).Trim()
  return @{ Url = [string]$c.baseUrl; Key = $key; Model = [string]$c.model }
}

function Invoke-Chat([string]$sys, [string]$user) {
  $c = Get-ApiConf
  $body = @{ model = $c.Model; messages = @(@{ role = 'system'; content = $sys }, @{ role = 'user'; content = $user }); max_tokens = 400; temperature = 0.3 } | ConvertTo-Json -Depth 6 -Compress
  $req = [System.Net.WebRequest]::Create($c.Url)
  $req.Proxy = $null; $req.Method = 'POST'; $req.Timeout = 60000
  $req.Headers.Add('Authorization', 'Bearer ' + $c.Key)
  $req.ContentType = 'application/json; charset=utf-8'
  $bytes = [System.Text.Encoding]::UTF8.GetBytes($body)
  $req.ContentLength = $bytes.Length
  $s = $req.GetRequestStream(); $s.Write($bytes, 0, $bytes.Length); $s.Close()
  $resp = $req.GetResponse()
  $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
  $json = $sr.ReadToEnd(); $sr.Close(); $resp.Close()
  $o = $json | ConvertFrom-Json
  return [string]$o.choices[0].message.content
}

function Get-TodayFailures {
  $today = (Get-Date -Format 'MM-dd')
  $out = New-Object System.Collections.ArrayList
  foreach ($lp in @((Join-Path $toolDir 'brain-log.txt'), (Join-Path $toolDir 'qq-bridge.log'))) {
    if (-not (Test-Path $lp)) { continue }
    $lines = @(Get-Content $lp -Encoding UTF8 -ErrorAction SilentlyContinue | Select-Object -Last 1500)
    foreach ($l in $lines) {
      if ($l -notmatch ('\[' + [regex]::Escape($today))) { continue }
      if ($l -notmatch '失败|拒绝|被拦|没有叫|不行|干不了|没权限|没做成|做不了|全部工具都试过|超时|跳过|报错|Exception') { continue }
      if ($l -match 'learn-log|self-learn|自由发言：这句不像') { continue }
      [void]$out.Add($l.Trim())
      if ($out.Count -ge 40) { break }
    }
    if ($out.Count -ge 40) { break }
  }
  return @($out)
}

function Read-Learnings {
  $p = Join-Path $toolDir 'learnings.md'
  if (-not (Test-Path $p)) { return @() }
  return @(Get-Content $p -Encoding UTF8 -ErrorAction SilentlyContinue | Where-Object { $_.Trim() -and $_.Trim() -ne '#' -and $_.Trim() -notmatch '^#' })
}

function Add-Lessons([string[]]$lessons) {
  $p = Join-Path $toolDir 'learnings.md'
  $sb = New-Object System.Text.StringBuilder
  $sb.AppendLine('## ' + (Get-Date -Format 'yyyy-MM-dd HH:mm') + ' 学到') | Out-Null
  foreach ($x in $lessons) { $sb.AppendLine('- ' + $x) | Out-Null }
  $sb.AppendLine('') | Out-Null
  if (-not (Test-Path $p)) {
    [System.IO.File]::WriteAllText($p, "# 鱼图自己学到的（自动记的，可以随时改）`r`n`r`n", (New-Object System.Text.UTF8Encoding($true)))
  }
  [System.IO.File]::AppendAllText($p, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))
}

function Read-State {
  $p = Join-Path $toolDir 'state\self-learn.json'
  if (Test-Path $p) { try { return ([System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) | ConvertFrom-Json) } catch { } }
  return [pscustomobject]@{ lastRun = ''; total = 0; hashes = @() }
}
function Save-State($st) {
  $p = Join-Path $toolDir 'state\self-learn.json'
  if (-not (Test-Path (Split-Path $p))) { New-Item -ItemType Directory -Path (Split-Path $p) -Force | Out-Null }
  [System.IO.File]::WriteAllText($p, ($st | ConvertTo-Json -Depth 4 -Compress), (New-Object System.Text.UTF8Encoding($false)))
}

switch ($Mode) {
  'status' {
    $st = Read-State
    $ls = Read-Learnings
    Write-Output ('上次跑：' + $(if ($st.lastRun) { $st.lastRun } else { '还没跑过' }))
    Write-Output ('累计学：' + $ls.Count + ' 条')
    if ($ls.Count -gt 0) { $ls | Select-Object -Last 5 | ForEach-Object { Write-Output ('  ' + $_) } }
    break
  }
  'apply' {
    $ls = @(Read-Learnings | Select-Object -Last 3)
    if ($ls.Count -eq 0) { Write-Output '还没有可应用的经验'; break }
    $gp = Join-Path $toolDir 'growth.md'
    $add = "`r`n## 日常经验（从失败里学到的）`r`n" + (($ls | ForEach-Object { '- ' + ($_ -replace '^- ', '') }) -join "`r`n") + "`r`n"
    [System.IO.File]::AppendAllText($gp, $add, (New-Object System.Text.UTF8Encoding($false)))
    Write-Output ('已把 ' + $ls.Count + ' 条经验写进 growth.md')
    break
  }
  default {
    $fails = @(Get-TodayFailures)
    if ($fails.Count -eq 0) {
      Say '今天没抓到失败/被拦的记录，跳过'
      Write-Output '今天没抓到可学的（没有失败记录）'
      break
    }
    $sys = '你在帮一个中文 AI 桌宠“鱼图”总结今天她自己踩的坑。下面是她今天日志里出问题的片段（工具失败、被拒、被拦、超时）。请提炼最多 ' + $MaxLessons + ' 条“以后再遇到就不会再错”的可复用经验，每条一句话、15-40 字、具体可执行（比如“读大文件先看行数再分段读”“群规则用 group-mode，不要自己编回复”）。没有真正可学的就只输出 NONE。只输出经验条目，每行以「- 」开头。'
    $user = ($fails -join "`n")
    if ($user.Length -gt 6000) { $user = $user.Substring($user.Length - 6000) }
    $ans = ''
    try { $ans = Invoke-Chat $sys $user } catch { Say ('学的时候 API 失败: ' + $_.Exception.Message) }
    $lessons = @()
    foreach ($ln in ($ans -split "`r?`n")) {
      $x = $ln.Trim()
      if ($x -match '^-+\s*(.+)$') { $lessons += $Matches[1].Trim() }
      elseif ($x -and $x -notmatch '^NONE$' -and $x.Length -le 80) { $lessons += $x }
      if ($lessons.Count -ge $MaxLessons) { break }
    }
    $st = Read-State
    $hashes = @($st.hashes)
    $fresh = @()
    foreach ($x in $lessons) {
      $h = [System.BitConverter]::ToString([System.Security.Cryptography.SHA1]::Create().ComputeHash([System.Text.Encoding]::UTF8.GetBytes($x)))
      if ($hashes -notcontains $h) { $fresh += $x; $hashes += $h }
    }
    if ($fresh.Count -eq 0) { Write-Output '这次没提炼出新东西'; break }
    if ($DryRun) { Write-Output ('[DryRun] 会记：'); $fresh | ForEach-Object { Write-Output ('  - ' + $_) }; break }
    Add-Lessons $fresh
    $st.lastRun = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'); $st.total = [int]$st.total + $fresh.Count; $st.hashes = @($hashes | Select-Object -Last 80)
    Save-State $st
    Say ('学了 ' + $fresh.Count + ' 条：' + ($fresh -join ' | '))
    Write-Output ('学了 ' + $fresh.Count + ' 条：'); $fresh | ForEach-Object { Write-Output ('  - ' + $_) }
    break
  }
}
