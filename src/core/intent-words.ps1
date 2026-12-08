# 2026-12-05 20:15 P3（WB 评审6 Q1 授权）：意图词的统一判定
# 为什么要有它：以前到处是裸 -match。一句话里出现「查」「记不记得」就当意图，
# 于是「别查了」「别问我记不记得」也会触发；引号里引用别人的话也会触发。
# 这里只做三件事：否定前缀不算、引号内不算、问句（可选）不算。
# 注意：危险命令的强确认（Test-StrongConfirm）不并进来——那是安全门，见 WB 评审6 Q4.3。

function Test-IntentWord {
  param(
    [string]$Text,
    [string]$Pattern,
    [switch]$QuestionBlocks,      # 问句不算意图（用于"让她去做事"这类触发）
    [int]$NegWindow = 4
  )
  if ([string]::IsNullOrWhiteSpace($Text) -or [string]::IsNullOrWhiteSpace($Pattern)) { return $false }

  $negRe = '(别|不要|不用|不许|不准|甭|勿|先别|无需|没有|没|不)\s*$'
  $openQ = '[「『“"''《【]'
  $closeQ = '[」』”"''》】]'

  foreach ($m in [regex]::Matches($Text, $Pattern)) {
    $idx = $m.Index
    $len = $m.Length

    # 1) 引号内（引用别人的话）不算
    $before = if ($idx -gt 0) { $Text.Substring(0, $idx) } else { '' }
    $nOpen = ([regex]::Matches($before, $openQ)).Count
    $nClose = ([regex]::Matches($before, $closeQ)).Count
    if ($nOpen -gt $nClose) { continue }

    # 2) 否定句不算：看「词所在半句的前半截」是否带否定
    #    2026-12-05 20:20 修正：原来只看词前 4 个字符结尾，漏了「别问我记不记得」「别提昨天」。
    #    现在取标点界定的半句前缀：含 别/不要/不用/不许/不准/甭/勿/无需 → 否定；
    #    但含 是不是/要不要/能不能… 的先当问句（问句归规则 3 处理，别在这里误杀）。
    $s0n = 0
    for ($i = $idx - 1; $i -ge 0; $i--) {
      if ('，。！？；,.!?;'.Contains([string]$Text[$i])) { $s0n = $i + 1; break }
    }
    $pre = if ($idx -gt $s0n) { $Text.Substring($s0n, $idx - $s0n) } else { '' }
    $preIsQ = ($pre -match '(是不是|要不要|能不能|会不会|有没有|可不可以|行不行|好不好)')
    if (-not $preIsQ -and ($pre -match '(别|不要|不用|不许|不准|甭|勿|无需)')) { continue }
    if (-not $preIsQ -and ($pre -match '(没有|没)\s*$')) { continue }

    # 3) 问句不算（可选）：看这个词所在的整句
    if ($QuestionBlocks) {
      $s0 = 0
      for ($i = $idx - 1; $i -ge 0; $i--) {
        if ('，。！？；,.!?;'.Contains([string]$Text[$i])) { $s0 = $i + 1; break }
      }
      $s1 = $Text.Length
      for ($i = $idx + $len; $i -lt $Text.Length; $i++) {
        if ('，。！？；,.!?;'.Contains([string]$Text[$i])) { $s1 = $i; break }
      }
      $clause = $Text.Substring($s0, [Math]::Max(0, $s1 - $s0))
      if ($clause -match '(是不是|要不要|能不能|会不会|有没有|可不可以|行不行|好不好)' -or $clause -match '(吗|呢|么|嘛)\s*$' -or $clause.Trim().EndsWith('?') -or $clause.Trim().EndsWith('？')) { continue }
    }

    return $true
  }
  return $false
}
