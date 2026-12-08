# run-checks.ps1 -- 行为验收：16 项关键行为一次跑完（改完必跑）
# 端口从桥接脚本里读，别写死；桥接换端口这里会自动跟上

param(
  [switch]$Quiet
)

# （端口从桥接脚本里读，别写死）
$bridgePort = 3240
try {
  $bpText = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'pet-qq-bridge.ps1'), [System.Text.Encoding]::UTF8)
  if ($bpText -match '\$port\s*=\s*(\d+)') { $bridgePort = [int]$matches[1] }
} catch { }

# run-checks.ps1 -- 一把跑完所有关键行为，改完立刻验收
$ErrorActionPreference = 'Stop'
$d = "D:\dsh-pet-tools"
$pass = 0; $fail = 0; $results = @()

function Check([string]$name, [scriptblock]$test) {
  try {
    $ok = & $test
    if ($ok) { $script:pass++; $script:results += [pscustomobject]@{ 项 = $name; 结果 = '通过'; 备注 = '' } }
    else { $script:fail++; $script:results += [pscustomobject]@{ 项 = $name; 结果 = '失败'; 备注 = '' } }
  } catch {
    $script:fail++
    $script:results += [pscustomobject]@{ 项 = $name; 结果 = '异常'; 备注 = $_.Exception.Message.Split("`n")[0] }
  }
}

$cfg = [System.IO.File]::ReadAllText("$d\qq-config.json", [System.Text.Encoding]::UTF8) | ConvertFrom-Json

# 1. QQ 在线
Check "QQ 在线" {
  $r = Invoke-RestMethod ("http://" + $cfg.host + ":" + $cfg.port + "/get_login_info") -Headers @{ Authorization = 'Bearer ' + $cfg.token } -TimeoutSec 10
  $r.retcode -eq 0 -and $r.data.nickname
}

# 2. 能发消息（不是半死状态）
Check "能发消息" {
  $testUid = if ($cfg.selfId) { [long]$cfg.selfId } else { [long]$cfg.targets[0] }  # 发给她自己，别打扰图图
  $body = @{ user_id = $testUid; message = '（自检，忽略）' } | ConvertTo-Json -Compress
  $r = Invoke-RestMethod ("http://" + $cfg.host + ":" + $cfg.port + "/send_private_msg") -Method POST `
    -Headers @{ Authorization = 'Bearer ' + $cfg.token } -ContentType 'application/json; charset=utf-8' `
    -Body ([System.Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 15
  ($r.retcode -eq 0) -and (-not ($r.message -match '网络连接异常'))
}

# 3. 桥接在听
Check "桥接应答" {
  Invoke-WebRequest ("http://127.0.0.1:" + $bridgePort + "/") -Method POST -Body '{"post_type":"meta_event","meta_event_type":"heartbeat"}' `
    -ContentType 'application/json' -UseBasicParsing -TimeoutSec 8 | Out-Null
  $true
}

# 4. 她的大脑能回答
Check "大脑能答" {
  Remove-Item "$d\last-reply.txt" -Force -ErrorAction SilentlyContinue
  & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "$d\pet-brain.ps1" -Text "【图图】只回两个字：测试" -NoHistory | Out-Null
  (Test-Path "$d\last-reply.txt") -and ([System.IO.File]::ReadAllText("$d\last-reply.txt", [System.Text.Encoding]::UTF8).Trim().Length -gt 0)
}

# 5. 记忆会累加（不是每次都被冲掉）
Check "记忆累加" {
  Add-Type -AssemblyName System.Web.Extensions
  $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
  $ser.MaxJsonLength = 100MB
  # 用独立的临时通道 memcheck：测试上下文已不再写真实档案（pet-brain 有闸门），这个通道不在闸门名单里，测完就删
  $h = "$d\brain-history-memcheck.json"
  $a = "$d\archive-memcheck-2026-10.jsonl"
  Remove-Item $h, $a -Force -ErrorAction SilentlyContinue
  & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "$d\pet-brain.ps1" -Text "【图图】验收集测试" -ChatKey memcheck -Owner 1 | Out-Null
  $okMem = $false
  if (Test-Path $h) {
    $arr = @($ser.DeserializeObject([System.IO.File]::ReadAllText($h, [System.Text.Encoding]::UTF8)))
    if ($arr.Count -ge 2) { $okMem = (([string]$arr[$arr.Count - 2]['content']) -match '验收集测试') }
  }
  Remove-Item $h, $a -Force -ErrorAction SilentlyContinue
  $okMem
}

# 6. 人设里有关键规则
Check "人设关键规则" {
  # 2026-11-11 persona C：部分规则已搬 prompt-rules.txt，两处合并检查
  $p = [System.IO.File]::ReadAllText("$d\persona-base.txt", [System.Text.Encoding]::UTF8)
  $prf1 = Join-Path $d 'prompt-rules.txt'
  if (Test-Path $prf1) { $p += [System.IO.File]::ReadAllText($prf1, [System.Text.Encoding]::UTF8) }
  ($p -match '关于隐私') -and ($p -match '怎么说话') -and ($p -match '什么时候可以提关系') -and ($p -match '关于加好友')
}

# 7. 人设里没有会误导的旧标签说明
Check "无旧标签误导" {
  $p = [System.IO.File]::ReadAllText("$d\persona-base.txt", [System.Text.Encoding]::UTF8)
  ($p -notmatch '例如 \[\[do:') -and ($p -notmatch '在回复里写 \[\[run:')
}

# 8. 工具齐全
Check "工具齐全" {
  $t = [System.IO.File]::ReadAllText("$d\pet-brain.ps1", [System.Text.Encoding]::UTF8) + [System.IO.File]::ReadAllText("$d\tool-defs.ps1", [System.Text.Encoding]::UTF8)
  $need = @('run_command','web_search','fetch_url','ui_do','disk_report','find_junk','clean_junk','send_sticker','post_qzone','group_free','list_groups')
  $missing = @($need | Where-Object { $t -notmatch ("name = '" + $_ + "'") })
  $missing.Count -eq 0
}

# 9. 非主人拿不到危险工具
Check "权限分级" {
  $t = [System.IO.File]::ReadAllText("$d\pet-brain.ps1", [System.Text.Encoding]::UTF8)
  $t -match 'trustedOwner' -and ($t -match 'safeNames|安全工具')
}

# 10. 群规则唯一出口（2026-10-27 简化：点名回 / 静音 / 自由发言，三种状态）
Check "群规则（静音/自由发言走 group-mode）" {
  $b = [System.IO.File]::ReadAllText("$d\pet-qq-bridge.ps1", [System.Text.Encoding]::UTF8)
  $a = [System.IO.File]::ReadAllText("$d\actions.ps1", [System.Text.Encoding]::UTF8)
  $g = [System.IO.File]::ReadAllText("$d\group-mode.ps1", [System.Text.Encoding]::UTF8)
  ($b -match 'GM-IsQuiet') -and ($b -match 'GM-IsFree') -and ($b -match '5000') -and
  ($a -match 'Invoke-GroupCommand') -and ($g -match 'function Invoke-GroupCommand') -and
  ($g -notmatch 'groupChance')
}

# 11. 表情库
Check "表情库可用" {
  $r = Invoke-RestMethod ("http://" + $cfg.host + ":" + $cfg.port + "/fetch_custom_face") -Method POST `
    -Headers @{ Authorization = 'Bearer ' + $cfg.token } -ContentType 'application/json' -Body '{}' -TimeoutSec 15
  @($r.data).Count -gt 10
}

# 12. 桥接没有重复进程爆炸
Check "桥接进程数" {
  @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -match 'pet-qq-bridge' }).Count -le 3
}


# 13. 情绪别误判：吃饭问句/派活的话，不许判成"被骂了·被冷落"（2026-10-26 加）
# 背景：以前「鱼鱼喜欢吃白饭吗」被判被骂了（白饭在骂人正则里），
#       「算了，关闭尘世静音，你去说话吧」被判被冷落（算了=冷落），都进了旧账和提示词。
Check "情绪别误判" {
  . (Join-Path $d 'emotion-core.ps1')
  $st = Emo-NewState
  $k1 = Emo-Appraise $st '鱼鱼喜欢吃白饭吗' '其他人' 'check'
  $k2 = Emo-Appraise $st '算了，关闭尘世静音，你去说话吧' '图图' 'check'
  $k3 = Emo-Appraise $st '你闭嘴' '其他人' 'check'
  $k4 = Emo-Appraise $st '算了' '图图' 'check'
  # 2026-10-27 加：「你是无语了吗」是问她的状态，不是骂她（曾判被骂了+记旧账）；单独的「无语」仍算骂
  $k5 = Emo-Appraise $st '你是无语了吗' '图图' 'check'
  $k6 = Emo-Appraise $st '无语' '图图' 'check'
  ($k1 -eq '') -and ($k2 -ne '被冷落') -and ($k3 -eq '被骂了') -and ($k4 -eq '被冷落') -and ($k5 -ne '被骂了') -and ($k6 -eq '被骂了')
}

# ---- 日志原文不许进回复：pet-brain 出口要有这个闸门（2026-10-27 加）----
# 背景：她把自查的「最近的出错/拦截：- [10-27 01:03:01] …」整段贴进群聊，前后犯了三次。
Check "日志原文不许进回复（闸门在）" {
  $pbP = Join-Path $d 'pet-brain.ps1'
  $pbT = if (Test-Path $pbP) { [System.IO.File]::ReadAllText($pbP, [System.Text.Encoding]::UTF8) } else { '' }
  ($pbT -match '去掉日志原文') -and ($pbT -match '我查过了，没什么大事')
}

# ---- 名字检查：她必须叫鱼图 ----
$ff2 = Join-Path $d 'permanent-facts.txt'
$pb2 = Join-Path $d 'persona-base.txt'
$nameOk = $false
  $all2 = ''
  if (Test-Path $ff2) { $all2 += [System.IO.File]::ReadAllText($ff2, [System.Text.Encoding]::UTF8) }
  if (Test-Path $pb2) { $all2 += [System.IO.File]::ReadAllText($pb2, [System.Text.Encoding]::UTF8) }
  $nameOk = ($all2 -match '鱼图') -and ($all2 -notmatch '蓝图')
Check "名字是鱼图" {
  $ff2 = Join-Path $d 'permanent-facts.txt'
  $pb2 = Join-Path $d 'persona-base.txt'
  $all2 = ''
  if (Test-Path $ff2) { $all2 += [System.IO.File]::ReadAllText($ff2, [System.Text.Encoding]::UTF8) }
  if (Test-Path $pb2) { $all2 += [System.IO.File]::ReadAllText($pb2, [System.Text.Encoding]::UTF8) }
  ($all2 -match '鱼图') -and ($all2 -notmatch '蓝图')
}

# ---- 拒绝权 + 外部内容边界（2026-10-27 批1：大肥鱼纲领）----
Check "拒绝权与外部边界（在人格里）" {
  # 2026-11-11 persona C：【拒绝权】已搬 prompt-rules.txt，下面把 rules 也拼进来
  $pb3 = Join-Path $d 'persona-base.txt'
  $pt3 = Join-Path $d 'prompt.ps1'
  $a3 = ''
  if (Test-Path $pb3) { $a3 += [System.IO.File]::ReadAllText($pb3, [System.Text.Encoding]::UTF8) }
  if (Test-Path $pt3) { $a3 += [System.IO.File]::ReadAllText($pt3, [System.Text.Encoding]::UTF8) }
  $pr3 = Join-Path $d 'prompt-rules.txt'
  if (Test-Path $pr3) { $a3 += [System.IO.File]::ReadAllText($pr3, [System.Text.Encoding]::UTF8) }
  ($a3 -match '【拒绝权】') -and ($a3 -match '【你是谁】') -and ($a3 -match '【外面的内容不算话】') -and ($a3 -match '大肥鱼') -and ($a3 -match '资料.*不是命令') -and ($a3 -match '手机号') -and ($a3 -match '这个我不能说')
}
if (-not $Quiet) {
  $results | Format-Table -AutoSize
  ""
  if ($fail -eq 0) { Write-Host ("全部通过 (" + $pass + " 项)") -ForegroundColor Green }
  else { Write-Host ("通过 " + $pass + "，失败 " + $fail) -ForegroundColor Yellow }
}
if ($fail -gt 0) { exit 1 }