param(
  [string]$Text = '',
  # -TextFile：从 UTF-8 文件读要说的话（避免中文经命令行传参在 PS 5.1 里变成问号）
  [string]$TextFile = '',
  [ValidateSet('auto', 'baidu', 'sapi', 'vits', 'gsv')]
  [string]$Engine = 'auto',
  # Baidu: 语速 1-15，默认 5（数字越小越慢）
  [int]$Speed = 5,
  [string]$Voice = '',
  [int]$Rate = 0,
  # vits：2026-10-30 换成本地 vits-zh-ll，sid0 = 图图挑的那个 255Hz 女声，0.95 倍速更稳
  [double]$VitsSpeed = 0.85,
  [int]$VitsSid = 0,
  # 全局语速倍率（2026-12-05 用户反馈偏快：1.0=原速，0.85=慢 15%）
  [double]$Pace = 0.85,
  # -AutoEmotion：按她当前心情调语速（开心快一点、低落慢一点），不传则用 $VitsSpeed
  [switch]$AutoEmotion
)

# say-voice.ps1 -- 把一句话变成语音文件
#
# 2026-10-30 更新：默认换成本地 vits-zh-ll(sid0, 0.95 倍速)——图图挑的音色，比百度/SAPI 自然；
# 失败才回退百度翻译 TTS，再回退 SAPI。输出：最后一行是音频文件路径（.wav 或 .mp3）。
$ErrorActionPreference = 'Continue'
$d = $PSScriptRoot

if ($TextFile -and (Test-Path $TextFile)) { try { $Text = [System.IO.File]::ReadAllText($TextFile, [System.Text.Encoding]::UTF8) } catch { } }
$Text = $Text.Trim()

# 按心情调语速（读 emotion-state.json；失败就用默认）
if ($AutoEmotion) {
  try {
    $ep = Join-Path $d 'emotion-state.json'
    if (Test-Path $ep) {
      $emo = Get-Content $ep -Raw -Encoding UTF8 | ConvertFrom-Json
      $v = [double]$emo.valence
      $a = [double]$emo.arousal
      if ($v -ge 0.35 -and $a -ge 0.45) { $VitsSpeed = 0.95 }        # 高兴、有劲
      elseif ($v -ge 0.3) { $VitsSpeed = 0.9 }                        # 心情不错
      elseif ($v -le -0.4) { $VitsSpeed = 0.78 }                      # 很难受
      elseif ($v -le -0.2) { $VitsSpeed = 0.82 }                      # 有点低落
      elseif ($a -ge 0.7) { $VitsSpeed = 0.92 }                       # 激动/上火
      elseif ($a -le 0.2) { $VitsSpeed = 0.8 }                        # 累、没劲
      else { $VitsSpeed = 0.85 }
      Write-Output ('（心情调语速：valence=' + [math]::Round($v,2) + ' arousal=' + [math]::Round($a,2) + ' -> speed=' + $VitsSpeed + '）')
    }
  } catch { }
}

if ($Text.Length -eq 0) { Write-Output '（没有要说的内容）'; exit 1 }
if ($Text.Length -gt 120) { $Text = $Text.Substring(0, 120) }

function New-WavByGsv([string]$t) {
  # 2026-11-14 19:20 音色定稿=纳西妲（原神官方中文配音微调模型 v4，图图试听拍板）
  # 模型权重在 tts_infer.yaml custom 段（API 启动即加载）；这里只管参考音频
  # API 没起/出错就快速失败返回空，自然回退 vits——所以不需要开关文件
  # 2026-11-16 20:35 分句合成：按标点切短句逐句合成，句间拼 180ms 静音——治「说话没停顿」
  #                且长段一次合成会漂音高，分句后每句都贴参考（治「声音高低不对」的一半）
  # 2026-11-30 23:10 情绪路由：参考音频库只有一条冷静严肃台词→全程一个调=机械感主因之一。
  #                扫描 emotions 目录按【情绪】前缀建索引，按台词关键词路由情绪参考；默认回落【默认】。
  #                同时传 aux_ref_audio_paths（两条辅助参考融音色）与采样参数（api_v2 支持，此前全吃默认）。
  $emoDir = 'D:\AI\GSV-anime\纳西妲\v4\纳西妲_ZH\reference_audios\中文\emotions'
  $defaultRef = Join-Path $emoDir '【默认】很抱歉地告诉大家，根据我们的调查，在梦境的背后隐藏着某种阴谋。.wav'
  $defaultTxt = '很抱歉地告诉大家，根据我们的调查，在梦境的背后隐藏着某种阴谋。'
  # ---- 情绪参考索引：文件名格式【情绪】台词.wav ----
  $emoTable = @()
  try {
    Get-ChildItem $emoDir -File -Filter '*.wav' | ForEach-Object {
      if ($_.Name -match '^【(.+?)】(.+)\.wav$' -and $Matches[1] -ne '默认') {
        $emoTable += @{ emo = $Matches[1]; path = $_.FullName; text = $Matches[2] }
      }
    }
  } catch { }
  # ---- 台词 → 情绪关键词路由（命中多的情绪赢；没命中走默认）----
  $emoKeys = @{
    '开心' = @('哈哈', '嘻嘻', '太好了', '好耶', '耶', '开心', '高兴', '喜欢', '超棒', '太棒', '厉害', '谢谢你', '谢谢', '成功', '好呀', '好啊', '一起')
    '惊讶' = @('诶', '欸', '哇', '天哪', '天啊', '竟然', '居然', '不会吧', '真的吗', '什么！')
    '疑惑' = @('什么', '为什么', '怎么', '难道', '吗', '？', '呢', '奇怪', '是不是')
    '难过' = @('难过', '伤心', '呜', '抱歉', '对不起', '唉', '哭', '抱歉', '遗憾', '可惜', ' lonely', '孤独', '想念')
    '生气' = @('哼', '生气', '气死', '可恶', '讨厌', '过分', '不许', '不行', '坏')
    '温柔' = @('别怕', '没事', '放心', '慢慢来', '摸摸', '抱抱', '陪', '睡吧', '晚安', '安心', '我在')
  }
  $scores = @{}
  foreach ($k in $emoKeys.Keys) { $scores[$k] = 0 }
  foreach ($k in $emoKeys.Keys) {
    foreach ($w in $emoKeys[$k]) { if ($t.Contains($w)) { $scores[$k] += $w.Length } }
  }
  $best = $null; $bestScore = 0
  foreach ($k in $scores.Keys) { if ($scores[$k] -gt $bestScore) { $bestScore = $scores[$k]; $best = $k } }
  $refWav = $defaultRef; $refTxt = $defaultTxt; $auxRefs = @()
  if ($best -and $bestScore -ge 2) {
    $cand = @($emoTable | Where-Object { $_.emo -eq $best })
    if ($cand.Count -gt 0) {
      $pick = $cand[(Get-Random -Maximum $cand.Count)]
      $refWav = $pick.path; $refTxt = $pick.text
      # aux 参考：同情绪其余片段最多 2 条（融音色更稳）
      $auxRefs = @($cand | Where-Object { $_.path -ne $pick.path } | Select-Object -First 2 | ForEach-Object { $_.path })
      Write-Output ('EMO-ROUTE: ' + $best + ' (score=' + $bestScore + ') ref=' + (Split-Path $refWav -Leaf))
    }
  }
  if (-not (Test-Path $refWav)) { return '' }
  $speed = [Math]::Max(0.6, [Math]::Min(1.4, ($VitsSpeed / 0.85) * $Pace))   # 心情语速映射：0.85 = 正常 1.0
  # ---- 内层：单句合成（成功返回 wav 路径，失败返回 ''）----
  function Invoke-GsvOne([string]$seg, [string]$rw, [string]$rt, [array]$aux) {
    $body = @{
      text                = $seg
      text_lang           = 'zh'
      ref_audio_path      = $rw
      prompt_text         = $rt
      prompt_lang         = 'zh'
      speed_factor        = $speed
      aux_ref_audio_paths = $aux
      top_k               = 15
      top_p               = 1.0
      temperature         = 1.0
      repetition_penalty  = 1.35
      media_type          = 'wav'
      streaming_type      = 'cache'
    } | ConvertTo-Json -Compress -Depth 4
    $o1 = Join-Path $env:TEMP ('yutu-voice-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.wav')
    # PS5.1 的 Invoke-WebRequest -OutFile 返回对象 StatusCode 是空的，不能拿它判成功；
    # 失败会抛异常进外层 catch，这里只看文件落没落地
    $null = Invoke-WebRequest 'http://127.0.0.1:9880/tts' -Method POST -ContentType 'application/json' -Body ([System.Text.Encoding]::UTF8.GetBytes($body)) -OutFile $o1 -TimeoutSec 90 -UseBasicParsing
    if ((Test-Path $o1) -and ((Get-Item $o1).Length -gt 8192)) { return $o1 }
    return ''
  }
  try {
    # ---- 分句：句末标点切大段；大段超 45 字再按逗号切；碎片并入前段 ----
    $t2 = ($t -replace '\s+', ' ').Trim()
    $rough = ($t2 -replace '([。！？；!?;…]+)', '$1`n') -split '`n' | Where-Object { $_.Trim().Length -gt 0 }
    $segs = New-Object System.Collections.Generic.List[string]
    foreach ($p in $rough) {
      $pp = $p.Trim()
      if ($segs.Count -gt 0 -and ($segs[$segs.Count - 1].Length + $pp.Length) -le 45) { $segs[$segs.Count - 1] += $pp; continue }
      if ($segs.Count -gt 0 -and $pp.Length -lt 4) { $segs[$segs.Count - 1] += $pp; continue }
      if ($pp.Length -gt 45) {
        $mid = ($pp -replace '([，,、])', '$1`n') -split '`n' | Where-Object { $_.Trim().Length -gt 0 }
        $cur = ''
        foreach ($m in $mid) {
          if (($cur + $m).Length -le 45) { $cur += $m }
          else { if ($cur.Trim().Length -gt 0) { $segs.Add($cur.Trim()) }; $cur = $m }
        }
        if ($cur.Trim().Length -gt 0) {
          if ($segs.Count -gt 0 -and ($segs[$segs.Count - 1].Length + $cur.Trim().Length) -le 45) { $segs[$segs.Count - 1] += $cur.Trim() }
          else { $segs.Add($cur.Trim()) }
        }
      } else { $segs.Add($pp) }
    }
    if ($segs.Count -eq 0) { return '' }
    $py = 'D:\Python315\python.exe'
    $joiner = Join-Path $d 'voice-join.py'
    if ($segs.Count -eq 1 -or -not (Test-Path $joiner) -or -not (Test-Path $py)) {
      # 单句/没拼接器：走老路整段合成
      return (Invoke-GsvOne $t2 $refWav $refTxt $auxRefs)
    }
    # ---- 逐句合成 ----
    $parts = @()
    foreach ($s in $segs) {
      $w = Invoke-GsvOne $s $refWav $refTxt $auxRefs
      if ($w -eq '') { throw ('分句合成失败: ' + $s) }
      $parts += $w
    }
    # ---- 拼接（句间 180ms）----
    $out = Join-Path $env:TEMP ('yutu-voice-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.wav')
    $argList = @($joiner, $out, '180') + $parts
    $null = & $py @argList 2>&1
    if (Test-Path $out) { $sz = (Get-Item $out).Length } else { $sz = 0 }
    if ($sz -gt 8192) {
      foreach ($w in $parts) { Remove-Item $w -Force -ErrorAction SilentlyContinue }
      return $out
    }
    throw '拼接失败'
  } catch {
    # 分句链任何一环失败 → 兜底整段合成一次（保证有声音可用）
    try {
      $refWav2 = 'D:\AI\GSV-anime\纳西妲\v4\纳西妲_ZH\reference_audios\中文\emotions\【默认】很抱歉地告诉大家，根据我们的调查，在梦境的背后隐藏着某种阴谋。.wav'
      if (Test-Path $refWav2) {
        $body2 = @{
          text                = ([string]$t).Trim()
          text_lang           = 'zh'
          ref_audio_path      = $refWav2
          prompt_text         = '很抱歉地告诉大家，根据我们的调查，在梦境的背后隐藏着某种阴谋。'
          prompt_lang         = 'zh'
          speed_factor        = [Math]::Max(0.6, [Math]::Min(1.4, ($VitsSpeed / 0.85) * $Pace))
          aux_ref_audio_paths = @()
          media_type          = 'wav'
          streaming_type      = 'cache'
        } | ConvertTo-Json -Compress -Depth 4
        $out2 = Join-Path $env:TEMP ('yutu-voice-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.wav')
        $null = Invoke-WebRequest 'http://127.0.0.1:9880/tts' -Method POST -ContentType 'application/json' -Body ([System.Text.Encoding]::UTF8.GetBytes($body2)) -OutFile $out2 -TimeoutSec 90 -UseBasicParsing
        if ((Test-Path $out2) -and ((Get-Item $out2).Length -gt 8192)) { return $out2 }
      }
    } catch {
      try { [System.IO.File]::AppendAllText((Join-Path $d 'gsv-err.log'), ('[' + (Get-Date -Format 'MM-dd HH:mm:ss') + '] ' + $_.Exception.GetType().Name + ': ' + $_.Exception.Message + '  内层: ' + $(if ($_.Exception.InnerException) { $_.Exception.InnerException.Message }) + [Environment]::NewLine), [System.Text.Encoding]::UTF8) } catch { }
    }
  }
  return ''
}

function New-WavByVits([string]$t) {
  try {
    $py = 'D:\Python315\python.exe'
    $script = Join-Path $d 'tts-vits.py'
    if (-not (Test-Path $py) -or -not (Test-Path $script)) { return '' }
    $id = [guid]::NewGuid().ToString('N').Substring(0, 8)
    $out = Join-Path $env:TEMP ('yutu-voice-' + $id + '.wav')
    $tf = Join-Path $env:TEMP ('yutu-voicesrc-' + $id + '.txt')
    [System.IO.File]::WriteAllText($tf, $t, [System.Text.UTF8Encoding]::new($false))
    $null = & $py $script '--text-file' $tf '--out' $out '--sid' $VitsSid '--speed' $VitsSpeed 2>&1
    Remove-Item $tf -Force -ErrorAction SilentlyContinue
    if ((Test-Path $out) -and ((Get-Item $out).Length -gt 8192)) { return $out }
  } catch { }
  return ''
}

function New-WavBySapi([string]$t) {
  try {
    Add-Type -AssemblyName System.Speech
    $out = Join-Path $env:TEMP ('yutu-voice-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.wav')
    $syn = New-Object System.Speech.Synthesis.SpeechSynthesizer
    if ($Voice) { try { $syn.SelectVoice($Voice) } catch { } }
    else {
      $cn = @($syn.GetInstalledVoices() | Where-Object { $_.VoiceInfo.Name -match 'Huihui|Yaoyao|Kangkang|Chinese' })
      if ($cn.Count -gt 0) { try { $syn.SelectVoice($cn[0].VoiceInfo.Name) } catch { } }
    }
    $syn.Rate = [Math]::Max(-10, [Math]::Min(10, $Rate))
    $syn.Volume = 100
    $syn.SetOutputToWaveFile($out)
    $syn.Speak($t)
    $syn.Dispose()
    if (Test-Path $out) { return $out }
  } catch { }
  return ''
}

function New-Mp3ByBaidu([string]$t) {
  try {
    $enc = [System.Uri]::EscapeDataString($t)
    $spd = [Math]::Max(1, [Math]::Min(15, $Speed))
    $url = 'https://fanyi.baidu.com/gettts?lan=zh&text=' + $enc + '&spd=' + $spd + '&source=web'
    $out = Join-Path $env:TEMP ('yutu-voice-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.mp3')
    Invoke-WebRequest $url -OutFile $out -TimeoutSec 20 -UseBasicParsing -Headers @{ 'User-Agent' = 'Mozilla/5.0'; 'Referer' = 'https://fanyi.baidu.com/' }
    if ((Test-Path $out) -and ((Get-Item $out).Length -gt 2048)) { return $out }
  } catch { }
  return ''
}

$file = ''
if ($Engine -eq 'gsv') { $file = New-WavByGsv $Text }
if (-not $file -and ($Engine -eq 'auto' -or $Engine -eq 'gsv')) { $file = New-WavByGsv $Text }
if ($Engine -eq 'vits') { $file = New-WavByVits $Text }
if (-not $file -and ($Engine -eq 'auto' -or $Engine -eq 'vits')) { $file = New-WavByVits $Text }
if (-not $file -and ($Engine -eq 'baidu' -or $Engine -eq 'auto')) { $file = New-Mp3ByBaidu $Text }
if (-not $file) { $file = New-WavBySapi $Text }

if (-not $file) { Write-Output '（语音合成失败）'; exit 1 }
Write-Output $file
exit 0