param([switch]$Json)

# self-check.ps1 -- 全系统自检，一次性看清哪儿不对
$ErrorActionPreference = 'Continue'
$d = "D:\dsh-pet-tools"
$issues = @()

function Line([string]$k, [string]$v, [string]$bad = '') {
  $mark = '  '
  if ($bad -and $v -match $bad) { $script:issues += ($k + ': ' + $v); $mark = '!!' }
  Write-Host ($mark + ' ' + $k.PadRight(14) + $v)
}

Write-Host '===== 时间 =====' -ForegroundColor Cyan
Line '系统时间' (Get-Date -Format 'yyyy-MM-dd HH:mm:ss dddd')
Line '时区' ((Get-TimeZone).Id + ' ' + (Get-TimeZone).BaseUtcOffset)
try {
  $req = [System.Net.WebRequest]::Create('https://cn.bing.com/'); $req.Proxy = $null; $req.Timeout = 10000; $req.Method = 'HEAD'
  $resp = $req.GetResponse(); $net = [datetime]::Parse($resp.Headers['Date']).ToLocalTime(); $resp.Close()
  $drift = [math]::Round(((Get-Date) - $net).TotalSeconds)
  Line '网络对时' ('偏差 ' + $drift + ' 秒') '^偏差 (-|[3-9][0-9]|[1-9][0-9]{2}) 秒'
} catch { Line '网络对时' '取不到' '取不到' }

Write-Host '===== QQ =====' -ForegroundColor Cyan
$cfg = $null
try { $cfg = [System.IO.File]::ReadAllText("$d\qq-config.json", [System.Text.Encoding]::UTF8) | ConvertFrom-Json } catch { }
if ($cfg) {
  $nick = ''
  try {
    $r = Invoke-RestMethod ("http://" + $cfg.host + ':' + $cfg.port + '/get_login_info') -Headers @{ Authorization = 'Bearer ' + $cfg.token } -TimeoutSec 8
    $nick = $r.data.nickname; Line '登录' ($nick + ' (' + $r.data.user_id + ')')
  } catch { Line '登录' '掉线' '掉线' }
  if ($nick) {
    try {
      $b = @{ user_id = $cfg.targets[0]; message = '' } | ConvertTo-Json -Compress
      Line '发送能力' '跳过测试（避免打扰）'
    } catch { }
  }
} else { Line '配置' '读不到 qq-config.json' '读不到' }

Write-Host '===== 桥接 =====' -ForegroundColor Cyan
$bp = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -match 'pet-qq-bridge' })
Line '进程数' ($bp.Count.ToString()) '(>2)'
$ok = $false
try {
  Invoke-WebRequest 'http://127.0.0.1:3125/' -Method POST -Body '{"post_type":"meta_event","meta_event_type":"heartbeat"}' -ContentType 'application/json' -UseBasicParsing -TimeoutSec 6 | Out-Null
  $ok = $true
} catch { }
Line '应答' ($(if ($ok) { '正常' } else { '无响应' })) '无响应'
if (Test-Path "$d\qq-bridge.log") {
  $log = Get-Content "$d\qq-bridge.log" -Encoding UTF8 -ErrorAction SilentlyContinue
  $errs = @($log | Where-Object { $_ -match '出错|失败' })
  Line '最近错误' ($errs.Count.ToString() + ' 条')
  if ($errs.Count -gt 0) { Write-Host ('     最后一条: ' + ($errs[-1] -replace '\s+', ' ')) -ForegroundColor DarkYellow }
  Line '最后活动' ($(if ($log.Count -gt 0) { $log[-1].Substring(0, [Math]::Min(20, $log[-1].Length)) } else { '无' }))
}
if (Test-Path "$d\send-failed.flag") { Line '发送失败标记' (Get-Content "$d\send-failed.flag" -Raw) '.*' } else { Line '发送失败标记' '无' }

Write-Host '===== 大脑 =====' -ForegroundColor Cyan
if (Test-Path "$d\brain-config.json") {
  $bc = [System.IO.File]::ReadAllText("$d\brain-config.json", [System.Text.Encoding]::UTF8) | ConvertFrom-Json
  Line '模型' ([string]$bc.model)
  Line '接口' ([string]$bc.baseUrl)
}
$tools = @(Select-String -Path "$d\pet-brain.ps1" -Pattern "name = '([a-z_]+)'" -AllMatches | ForEach-Object { $_.Matches } | ForEach-Object { $_.Groups[1].Value })
Line '工具数' ($tools.Count.ToString())
$p = [System.IO.File]::ReadAllText("$d\pet-brain.ps1", [System.Text.Encoding]::UTF8)
Line '权限分级' ($(if ($p -match 'trustedOwner') { '有' } else { '缺失' })) '缺失'
Line '危险拦截' ($(if ($p -match 'pending-danger') { '有' } else { '缺失' })) '缺失'
Line '时间注入' ($(if ($p -match '关于时间') { '有' } else { '缺失' })) '缺失'

Write-Host '===== 记忆 =====' -ForegroundColor Cyan
try {
  Add-Type -AssemblyName System.Web.Extensions -ErrorAction SilentlyContinue
  $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
  $ser.MaxJsonLength = 100MB
  $h = @($ser.DeserializeObject([System.IO.File]::ReadAllText("$d\brain-history.json", [System.Text.Encoding]::UTF8)))
  Line '她的记忆' ($h.Count.ToString() + ' 条')
  if ($h.Count -gt 0) {
    $lastRole = [string]$h[$h.Count - 1]['role']
    $lastTxt = [string]$h[$h.Count - 1]['content']
    Line '最后一条' ($lastRole + ': ' + $lastTxt.Substring(0, [Math]::Min(24, $lastTxt.Length)))
  }
} catch { Line '她的记忆' '读不出' '读不出' }

Write-Host '===== 结构 =====' -ForegroundColor Cyan
try { & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'brain-lint.ps1') | ForEach-Object { Write-Host ('   ' + $_) } } catch { Line '结构检查' '跑不了' '跑不了' }

Write-Host '===== 人设 =====' -ForegroundColor Cyan
$persona = [System.IO.File]::ReadAllText("$d\persona-base.txt", [System.Text.Encoding]::UTF8)
Line '字数' ($persona.Length.ToString())
foreach ($sec in @('性格', '怎么说话', '你能真的动手', '关于隐私', '什么时候可以提关系', '发说说', '关于图片', '关于加好友')) {
  Line $sec ($(if ($persona -match [regex]::Escape($sec)) { '有' } else { '缺' })) '^缺$'
}
Line '旧标签误导' ($(if ($persona -match '在回复里写 \[\[run:') { '有（要删）' } else { '无' })) '有'

Write-Host '===== 生活 =====' -ForegroundColor Cyan
if (Test-Path "$d\life-state.json") {
  $st = [System.IO.File]::ReadAllText("$d\life-state.json", [System.Text.Encoding]::UTF8) | ConvertFrom-Json
  Line '精力/心情' ([math]::Round([double]$st.energy).ToString() + ' / ' + [math]::Round([double]$st.mood).ToString())
  Line '好感' ([math]::Round([double]$st.affinity).ToString())
  Line '闹脾气' ([string]$st.sulking)
}
if (Test-Path "$d\diary.txt") {
  $dz = (Get-Item "$d\diary.txt").Length
  Line '日记' ([math]::Round($dz / 1KB, 1).ToString() + ' KB')
} else { Line '日记' '还没写' '还没写' }

Write-Host '===== 任务 =====' -ForegroundColor Cyan
foreach ($tn in @('DSH_Pet_Life', 'DSH_Pet_Sense', 'DSH_Pet_Memory', 'DSH_Pet_QQ_Guard', 'DSH_Pet_QQ_Watch', 'DSH_Pet_Diary')) {
  $t = Get-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue
  if ($t) {
    $info = Get-ScheduledTaskInfo -TaskName $tn -ErrorAction SilentlyContinue
    Line $tn ([string]$t.State + ' 下次 ' + ($(if ($info) { $info.NextRunTime } else { '?' }))) 'Disabled'
  } else { Line $tn '未注册' '未注册' }
}

Write-Host '===== 备份 =====' -ForegroundColor Cyan
if (Test-Path 'D:\dsh-pet-backup') {
  $baks = @(Get-ChildItem 'D:\dsh-pet-backup' -Directory | Sort-Object Name -Descending)
  Line '备份份数' ($baks.Count.ToString())
  if ($baks.Count -gt 0) { Line '最新一份' ($baks[0].Name + ' ' + $baks[0].LastWriteTime.ToString('MM-dd HH:mm')) }
}
try {
  $free = [math]::Round((Get-PSDrive C).Free / 1GB, 1)
  Line 'C盘剩余' ($free.ToString() + ' GB') '^([0-9]|1[0-9])\.'
} catch { }

Write-Host ''
if ($issues.Count -eq 0) {
  Write-Host '自检完成：没有发现问题' -ForegroundColor Green
} else {
  Write-Host ('自检完成：发现 ' + $issues.Count + ' 个问题') -ForegroundColor Yellow
  $issues | ForEach-Object { Write-Host ('  - ' + $_) -ForegroundColor Yellow }
}
