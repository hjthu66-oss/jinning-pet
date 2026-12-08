# 鱼图本地生图客户端：调本机 ComfyUI（127.0.0.1:8188）做 img2img
# WB 2026-11-12 交付。DS 接线用：替换/并行于 draw-image.ps1 的 CogView 路径
# 用法示例：
#   powershell -File draw-image-local.ps1 -PromptFile <英文tag文件> -OutFile <输出.png>
#   可选：-Ref <锚图> -Denoise 0.7 -Width 832 -Height 1216
param(
  [string]$Prompt = '',
  [string]$PromptFile = '',
  [string]$Label = '',
  # 2026-11-30 锚图护栏：默认 Ref 不再写死表情贴纸——场景类作画用 Q 版表情锚图会把头身比带成「头大身子小」。
  # 空值时按 prompt 智能选：带场景词 → 全身站姿锚图；否则 → 表情锚图。显式传 -Ref 仍优先。
  [string]$Ref = '',
  [double]$Denoise = 0.75,
  [int]$Width = 832,
  [int]$Height = 1216,
  [switch]$Wide,
  [switch]$Portrait,
  [string]$OutFile,
  [string]$PoseFile = '',
  [double]$CnStrength = 0.85,
  [double]$IpWeight = 0.0,
  [string]$IpRef = 'D:\dsh-pet-tools\外观\素材库\鱼图-素材-站姿-标准.png',
  [double]$IpEnd = 0.8,
  [string]$Lora = 'yutu-v2.safetensors',
  # 2026-11-15 图图「试试真实3D国漫风」：支持换底模（GuoFeng3.4=国风CG，SD1.5 底模——换它必须配 576x864 级尺寸+空 LoRA+无骨架）
  [string]$Ckpt = 'Illustrious-XL-v2.0.safetensors',
  [double]$LoraModel = 0.8,
  [double]$LoraClip = 0.9,
  [switch]$Sticker,
  [switch]$Object,
  [string]$ExtraNeg = '',
  # 2026-11-30 图图「磨砂感」：euler_ancestral 每步重加噪永不收敛=颗粒磨砂，默认改 euler（收敛干净）
  [string]$Sampler = 'dpmpp_2m',
  [string]$Scheduler = 'karras',
  [double]$Cfg = 0,
  [int64]$Seed = 0,
  [switch]$NoHires,
  # 2026-12-02 内存吃紧时跳过脸部/手部精修（YOLO 检测器要吃 1GB+ CPU 内存）
  [switch]$NoDetailer,
  # 2026-11-16 02:08 Nova 3DCG 测试用：纯文生图（不走锚图，denoise 1.0，构图全交 prompt）；
  # Allow3D=负面词去掉 3d/realistic/photo（换 3D 底模时必须开，否则负面词跟底模对着干）
  [switch]$Txt2Img,
  [switch]$Allow3D,
  # 2026-11-20 非自画泛画模式（图图反馈「画半天画不出来+作品不好看」）：非自画请求不再落 CogView，
  # 直喂 Illustrious 文生图；不挂 yutu LoRA/她的身份词，防止把任何画面都画成她
  [switch]$Scene,
  # 2026-11-16 10:45 v-pred 底模开关（ThreeDStock 等零 SNR v_prediction 模型，不加直出黑图）
  [switch]$VPred,
  # 2026-11-18 合照模式：画「鱼图和图图在一起」。锚图/骨架全是单人（img2img 构图会被单人锚图压回她一个人），
  # 故 Duo 强制走纯文生图（EmptyLatentImage，denoise 1.0），构图全交 prompt；她的脸仍由 yutu LoRA 管，
  # 图图的固定形象从 外观\图图形象.txt 读（夏/冬两行，按月份+prompt 季节词自动选）
  [switch]$Duo,
  # 2026-11-30 17:25 图图排查清单①3：VAE 可切换（传 models\vae\ 下的文件名，如 sdxl_vae_fp16fix.safetensors）
  [string]$Vae = '',
  # 2026-11-30 22:40 两段式质感管线的关闭开关（默认开：场景类作画自动加 SDXL base 低重绘质感转换段）
  [switch]$NoTexPass
)

# ---- 2026-12-04 生图清单：中文标签 → 确定性种子（同标签=同图），并记录可复现清单 ----
function Get-SeedFromLabel([string]$txt) {
  $h = [Security.Cryptography.SHA256]::Create()
  $bytes = $h.ComputeHash([Text.Encoding]::UTF8.GetBytes($txt))
  $hex = -join ($bytes[0..7] | ForEach-Object { $_.ToString('x2') })
  $big = [Numerics.BigInteger]::Parse('0' + $hex, [Globalization.NumberStyles]::HexNumber)
  $mod = [Numerics.BigInteger]::Parse('9223372036854775808')
  return [string][Numerics.BigInteger]::Remainder($big, $mod)
}
$LabelSeedApplied = $false
if ($Label -and -not $Seed -and -not $PSBoundParameters.ContainsKey('Seed')) {
  $Seed = [int64](Get-SeedFromLabel $Label)
  $LabelSeedApplied = $true
}

$ErrorActionPreference = 'Stop'
$base = 'http://127.0.0.1:8188'

# 2026-11-22 按需生图（老大点头）：ComfyUI 不再常驻，它和 GSV 语音抢内存/显存把语音挤掉多次。
# 现在改成：画之前先确保服务在跑（不在就冷启动，1-3 分钟），画完由 comfyui-idle.ps1 空闲 20 分钟关掉。
trap {
  try { Remove-Item (Join-Path $PSScriptRoot 'state\comfy-busy.lock') -Force -ErrorAction SilentlyContinue } catch { }
  [Console]::Error.WriteLine('ERR: ' + $_.Exception.Message)
  exit 1
}
$stateDirL = Join-Path $PSScriptRoot 'state'
if (-not (Test-Path $stateDirL)) { New-Item -ItemType Directory -Path $stateDirL -Force | Out-Null }
$busyLockL = Join-Path $stateDirL 'comfy-busy.lock'
$useStampL = Join-Path $stateDirL 'comfy-last-use.stamp'
$comfyReady = $false
try { $null = Invoke-WebRequest -UseBasicParsing -Uri ($base + '/system_stats') -TimeoutSec 4 -Proxy $null; $comfyReady = $true } catch { }
if (-not $comfyReady) {
  Write-Output 'COMFY-COLD-START: 生图服务没在跑，先拉起来（按需模式，冷启动 1-3 分钟）'
  try { & (Join-Path $PSScriptRoot 'start-comfyui.ps1') 6>$null } catch { Write-Output ('COMFY-START-ERR: ' + $_.Exception.Message) }
  for ($ci = 1; $ci -le 110; $ci++) {
    Start-Sleep -Seconds 6
    try { $null = Invoke-WebRequest -UseBasicParsing -Uri ($base + '/system_stats') -TimeoutSec 4 -Proxy $null; $comfyReady = $true; break } catch { }
  }
  if (-not $comfyReady) { throw ('ComfyUI 冷启动失败（' + ($ci * 6) + ' 秒内没起来）') }
  Write-Output ('COMFY-READY: 冷启动用了 ' + ($ci * 6) + ' 秒')
}

# 2026-12-02 画图前腾内存：GPT-SoVITS api 常驻占约 8GB 提交配额，生图时先停掉（下次语音调用会自动拉起）
$gFreeNow = 0
try { $gFreeNow = [math]::Round([double](Get-CimInstance Win32_OperatingSystem -EA SilentlyContinue).FreePhysicalMemory / 1MB, 2) } catch { }
if ($gFreeNow -gt 0 -and $gFreeNow -lt 3.5) {
  $gsvProcs = Get-CimInstance Win32_Process -Filter "Name='python.exe'" -EA SilentlyContinue | Where-Object { $_.CommandLine -match 'api_v2\.py' }
  foreach ($gp in $gsvProcs) {
    try { Stop-Process -Id $gp.ProcessId -Force; Write-Output ('MEM-RELIEF: 为生图停掉语音引擎 pid ' + $gp.ProcessId + '（下次说话会自动拉起）') } catch { }
  }
}
try {
  [IO.File]::WriteAllText($busyLockL, [string][DateTimeOffset]::Now.ToUnixTimeMilliseconds())
  [IO.File]::WriteAllText($useStampL, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
} catch { }

# ---- 提示词 ----
if (-not $Prompt -and $PromptFile) {
  if (-not (Test-Path $PromptFile)) { throw ('找不到 prompt 文件: ' + $PromptFile) }
  $Prompt = [System.IO.File]::ReadAllText($PromptFile, [Text.Encoding]::UTF8).Trim()
}
if (-not $Prompt) { throw 'prompt 是空的' }

# ---- 2026-12-04 画幅自动：广景（横构图，16:9）----
# 起因：她对风景/城市类题材也画 832x1216 竖图，远景显得「小气」；横构图同题材明显更好。
# 规则：prompt 命中广景词 + 调用方没显式指定 Width/Height → 1216x704（hires 1.5x 后 1824x1056）。
# 显式 -Width/-Height 优先级最高；-Portrait 可强制关掉自动横构图；-Wide 可强制横构图。
$__wideRe = '(?i)panorama|panoramic|wide shot|wide establishing|establishing shot|landscape|scenery|skyline|cityscape|street|road|bridge|river|mountain|forest|beach|ocean|sky|sunset|sunrise|dusk|dawn|night city|neon|alley|vending machine|railway|train station|广景|全景|远景|横构图|街道|城市|风景|山|海|天空|夜景|小巷|雨夜'
$__hasWH = $PSBoundParameters.ContainsKey('Width') -or $PSBoundParameters.ContainsKey('Height')
$__forceTxt2Img = $false
if ($Wide) {
  if (-not $PSBoundParameters.ContainsKey('Width')) { $Width = 1216 }
  if (-not $PSBoundParameters.ContainsKey('Height')) { $Height = 704 }
  $__forceTxt2Img = $true
  Write-Output ('ASPECT: wide(forced) ' + $Width + 'x' + $Height)
} elseif ((-not $Portrait) -and (-not $__hasWH) -and ($Prompt -match $__wideRe)) {
  $Width = 1216
  $Height = 704
  $__forceTxt2Img = $true
  Write-Output ('ASPECT: wide(auto 16:9) ' + $Width + 'x' + $Height + '  (hires 后 ' + [int]($Width*1.5) + 'x' + [int]($Height*1.5) + ')')
}

if ($Prompt -match '[\u4e00-\u9fff]') { Write-Warning 'prompt 含中文——Illustrious 模型吃 danbooru 英文 tag，中文先翻译再传（可用 GLM 现有 key 一步翻）' }

# ---- 2026-11-30 15:45 锚图护栏（图图「头大身子小」根因：场景作画用了 Q 版表情锚图）----
# 实测 0.85 denoise 下构图/头身比全被锚图带跑；表情-害羞.png 是三头半身旧设定图，只适合脸部/表情类特写。
# 2026-11-30 16:00 二次升级：换全身锚图后姿势/背景仍被锚图锁死（写「坐长椅看夕阳」还是站着）——
# 场景类作画彻底改走纯文生图（构图全交 prompt，脸/发由 yutu LoRA 锁），同合照模式思路。
if (-not $PSBoundParameters.ContainsKey('Ref') -or -not $Ref) {
  $anchorExpr = Join-Path $PSScriptRoot '外观\素材库\鱼图-素材-表情-害羞.png'
  $isScene = $Prompt -match '(?i)park|bench|sunset|sunrise|dusk|dawn|street|cafe|coffee|kitchen|bedroom|living room|classroom|library|school|beach|garden|outdoor|forest|city|shop|market|bridge|river|mountain|night sky|star|rain|snow|flower|greenhouse|window|balcony|aquarium|festival|fireworks|swimming|bookstore|temple|cave|canyon|cliff|desert|sand dune|ancient|ruins|palace|garden'
  if ($isScene -or $__forceTxt2Img) {
    $Txt2Img = $true
    Write-Output 'ANCHOR-GUARD: 场景类作画 → 纯文生图（构图全交 prompt，身份由 LoRA 锁；不再被锚图带歪头身比/姿势/背景）'
  } else {
    $Ref = if (Test-Path $anchorExpr) { $anchorExpr } else { $Ref }
    Write-Output 'ANCHOR: 表情/特写类 → 表情锚图'
  }
}

# 鱼图固定外观基准（英文 tag，img2img 锚图 + 这段双保险）
# 2026-11-13 02:55 WB：升级 v2 底模 + LoRA（yutu-v1）+ 发色锁词——定稿配方见 _ipa_final_fix.py
# 2026-11-29 图图给官方设定图对齐：发色改浅薰衣草紫（原深紫+高饱和蓝渐变太凶）、帽侧白色鳍翼补进底座
$fishBase = ('masterpiece, best quality, very aesthetic, (absurdres:1.15), highres, (very detailed hair:1.1), (detailed eyes:1.1), yutu, 1girl, solo, wavy hair, curly hair, (long hair:1.1), ahoge, (two-tone hair:1.15), ' +
  '(dark purple hair:1.2), (purple hair:1.15), lavender hair, (blue hair tips:1.1), gradient hair, hair between eyes, ' +
  '(purple beret:1.25), (white whale plush hair ornament:1.15), (white fin wings on hat:1.1), ' +
  'blue eyes, blush, (white shirt:1.15), sailor collar, (black bow:1.2), (beige cardigan:1.15), long sleeves, ' +
  # 2026-11-30 图图 6 张参照图对齐服装与身材：白水手领衬衫+大黑缎结+米色开衫+藏青鲸鱼百褶裙，禁白毛衣/白裙（旧设定错误服装）
  '(navy pleated skirt:1.25), (whale print:1.1), (frills:1.05), black belt, (black footwear:1.1), (proportionate legs:1.05), (detailed background:1.15), (intricate environment details:1.1), atmospheric lighting, (depth of field:1.05), ' +
  # 2026-11-30 21:58 图图三张敦煌参考（莫高窟/骆驼/月牙泉）定稿方向：强自然光硬朗光影+材质细节密度+锐利质感。
  # 拆解：intense/dynamic sunlight+crisp shadows（替代 soft 系）、texture 密度词、去 glow/bloom（AI 荧光感来源）。
  '(natural sunlight:1.05), (dynamic lighting:1.1), rim lighting, (crisp shadows:1.05), light particles, vibrant colors, (sharp focus:1.15), (highly detailed:1.05), (detailed texture:1.1), (textured surfaces:1.05), rich color grading, ' +
  # 2026-12-01 图图给提升词参考，吸收 6 项：正面锁手部结构（比只靠负面拦强）+白袜钉死防漂+大呆毛加权+线稿锐度+镜头光斑
  '(perfect hands:1.1), anatomically correct, (white kneehighs:1.1), (big ahoge:1.1), (sharp lineart:1.05), beautiful lens flare')
if ($Sticker) {
  # 2026-11-13 03:20：自制表情包模式——chibi 大表情贴纸，脸仍由 LoRA 管
  # 2026-11-13 04:02 图图「表情包主体得是头」：改大头贴纸配方。
  # 关键实测：这套管线是 img2img（构图=锚图），锚图是全身人物图 → chibi/face focus tag 压不住，画出全身立绘甚至双头崩坏。
  # 故贴纸模式改走纯文生图（EmptyLatentImage，denoise=1.0），构图全交 prompt，方形 1024 出图。
  $Denoise = 1.0
  $Width = 1024
  $Height = 1024
  $fishBase = ('masterpiece, best quality, yutu, 1girl, (solo focus:1.2), (chibi:1.35), simple background, white background, ' +
    '(face focus:1.35), (big head:1.2), close-up, looking at viewer, single character, ' +
    'wavy hair, curly hair, (long hair:1.1), ahoge, (two-tone hair:1.15), (purple hair:1.2), lavender hair, aqua streak, (blue hair tips:1.1), gradient hair, ' +
    '(purple beret:1.25), (white whale plush hair ornament:1.15), (white fin wings on hat:1.1), blue eyes, blush, (white shirt:1.1), (black bow:1.2)')
  $neg = ('expression sheet, emoticon sheet, multiple heads, repeated face, sticker sheet, multiple panels, collage, grid, 4koma, comic panel, multiple views, multiple girls, two girls, second person, inset, corner portrait, floating head, extra head, thought bubble, decapitated head, ' +
    'full body, standing, legs, lower body, wide shot, whole body, distant, ' +
    'mermaid tail, whale tail, animal tail, large whale, real whale, ' +
    'bad hands, extra fingers, extra limbs, bad anatomy, watermark, signature, jpeg artifacts, blurry, lowres, ' +
    '3d, realistic, photo, pink hat, red hat, brown hair, blonde hair, cyan hair, ' +
    'text, speech bubble, border, frame, grey background, gray background')
} elseif ($Ckpt -match 'ThreeDStock') {
  # 2026-11-16 12:55 图图拍板 3D 画风分支：ThreeDStock 立体渲染底模（风景/动物/静物）。
  # 无人味基础 tag（fishBase 的 yutu/1girl 会把女孩硬塞进任何画面），画风全交提示词；不挂 LoRA
  $Lora = ''
  $fishBase = '3d render style, volumetric lighting, highly detailed, best quality, depth of field'
  $neg = ('lowres, bad anatomy, watermark, signature, jpeg artifacts, blurry, text, speech bubble, ' +
    'greasy skin, oily skin, plastic sheen, large whale, giant whale')
} elseif ($Scene) {
  # 2026-11-20 非自画泛画：画风统一走 Illustrious 动漫管线；她的身份词全排除（可画别的女孩，但不许长成她）
  # 2026-11-20 03:58 实测血泪：负面词里带权重语法 (x:1.2) 会把整张图毒成荧光平涂色块（4 个种子全复现；
  # 去掉权重同词立刻干净）——负面词一律不许带权重括号！身份词就用普通写法。
  $Lora = ''
  # 2026-11-21 01:05 图图拿参考画风对比「别人同配置怎么打得出来」：答案是底模。
  # 风格化题材（无 LoRA 的 Scene 模式）自动切 noobAI-XL（NAI 系，淡彩锐利，同 tag 细节密度远超 Illustrious）；
  # 显式传 -Ckpt 或文件缺失则尊重传入值。画自己分支不受影响（yutu LoRA 是 Illustrious 上训的）。
  $noobCkpt = 'D:\AI\ComfyUI_windows_portable\ComfyUI\models\checkpoints\NoobAI-XL-v1.0.safetensors'
  if ($Ckpt -eq 'Illustrious-XL-v2.0.safetensors' -and (Test-Path $noobCkpt)) {
    $Ckpt = 'NoobAI-XL-v1.0.safetensors'
    $script:_noobNeg = 'worst quality, old, early, nsfw, signature, username, logo, mammal, anthro, furry, ambiguous form, feral, semi-anthro'
    Write-Output 'STYLE-MODEL: Scene 风格化题材 → 自动切 noobAI-XL（画自己仍走 Illustrious+LoRA）'
  }
  # 2026-11-20 03:58 实测血泪：负面词里带权重语法 (x:1.2) 会把整张图毒成荧光平涂色块（4 个种子全复现；
  # 2026-11-21 00:22 图图拿两张参考画风问「为什么画不出」：原来 fishBase 硬塞 soft anime style/soft lighting，
  # 会把她写的风格词稀释成同一种平庸软光。她带了明确风格词时氛围全让位给她——fishBase 只留画质词。
  if ($Prompt -match '(?i)pastel|watercolor|dreamy|ethereal|soft color|light particles|white theme|dramatic|gold|ornate|black background|dark atmosphere|chiaroscuro|monochrome|impressionis') {
    $fishBase = 'masterpiece, best quality, (absurdres:1.15), highres, detailed background, detailed'
    Write-Output 'STYLE-PASS: 她带了风格词，氛围全交她（不强塞 soft anime style）'
  } else {
    $fishBase = ('masterpiece, best quality, (absurdres:1.15), highres, soft anime style, soft lighting, depth of field, ' +
      'detailed background, detailed')
  }
  $neg = ('worst quality, low quality, bad hands, extra fingers, missing fingers, extra digits, fewer digits, wrong fingers, ' +
    'extra limbs, bad anatomy, bad proportions, deformed, long neck, watermark, signature, jpeg artifacts, blurry, lowres, ' +
    '3d, realistic, photo, text, speech bubble, border, frame, ' +
    'yutu, two-tone hair, purple hair, lavender hair, gradient hair, purple beret, whale plush hair ornament, white fin wings on hat, whale fin, ' +
    'multiple views, multiple panels, collage')
  # noobAI 走 e621 负面解药（furry 渗漏），拼在 Scene 负面之后
  if ($script:_noobNeg) { $neg = ($neg + ', ' + $script:_noobNeg); $script:_noobNeg = $null }
} elseif ($Object) {
  # 2026-11-13 03:55：单画物件模式——她展示自己的东西（魔方/手办/拼图…）的特写。
  # 实测 LoRA 0.8 下物件图必被拉成人物（训练集全人物照），故：人物 tag 全去 + negative 排人 + 不挂 LoRA（画风由底模+锚图底保证统一）
  $Lora = ''
  $fishBase = ('masterpiece, best quality, soft anime style, soft lighting, depth of field, detailed, ' +
    'object focus, still life, close-up')
  $neg = ('1girl, girl, woman, person, human, face, yutu, personification, moe anthropomorphism, ' +
    'bad anatomy, watermark, signature, jpeg artifacts, blurry, lowres, ' +
    '3d, realistic, photo, text, speech bubble, border, frame, multiple views')
} else {
  # 2026-11-27 质量闸补强：worst/low quality、手部细节词、形体失真词——负面词一律不带权重括号（铁律）
  # 2026-11-30 光影闸：排硬光/过曝/闷暗/失焦，与底座柔光词组对冲
  $neg = ('worst quality, low quality, bad hands, extra fingers, missing fingers, extra digits, fewer digits, wrong fingers, ' +
    'extra limbs, bad anatomy, bad proportions, deformed, long neck, mutated, watermark, ' +
    'signature, jpeg artifacts, blurry, lowres, cat ears, animal ears, chibi, 3d, realistic, photo, ' +
    'pink hat, red hat, brown hair, blonde hair, cyan hair, long dress, wedding dress, ' +
    'mermaid tail, cleavage, sexy, ' +
    'flat color, cel shading, thick outlines, hard shading, flat shading, simple eyes, ' +
    # 2026-12-01 樱花测试案：单腿袜（不对称 legwear 是 danbooru 常见 tag）→ 负面钉死成对袜
    'asymmetrical legwear, single kneehighs, mismatched legwear, ' +
    'harsh lighting, overexposure, dim lighting, dull colors, washed out colors, out of focus, ' +
    'big head, small body, deformed body, ' +
    'short legs, stumpy legs, elongated legs, disproportionately long legs, ' +
    'animal tail, real whale, fish tail, large whale, whale in sky, flying whale')
}
$posTags = $fishBase + ', ' + $Prompt.Trim().TrimEnd('。')

# ---- 2026-11-18 合照模式：分区绘制。她的外貌词只管左半区，他的词只管右半区 ----
# 背景（11-18 上午实测）：她全套外貌词作用于全图时，男孩被染成「男版鱼图」（紫发/连她的紫贝雷帽都戴上）。
# 修法：ConditioningSetArea 把条件分区——左区=她（yutu+外貌），右区=图图（tutuLook），全图 base=画质+couple+场景互动词。
if ($Duo) {
  $Txt2Img = $true
  $Denoise = 1.0
  # 图图形象默认值（黑发微分碎盖+眼镜；夏=白短袖，冬=米色卫衣）。外观\图图形象.txt 可覆盖：
  #   夏: <tag>
  #   冬: <tag>
  $tutuSummer = '(1boy:1.4), (black hair:1.55), short hair, choppy layered hair, parted bangs, glasses, (white t-shirt:1.15), short sleeves, (long pants:1.1), casual, (male focus:1.1)'
  $tutuWinter = '(1boy:1.4), (black hair:1.55), short hair, choppy layered hair, parted bangs, glasses, (beige hoodie:1.15), long sleeves, (long pants:1.1), casual, (male focus:1.1)'
  $tutuLookF = 'D:\dsh-pet-tools\外观\图图形象.txt'
  if (Test-Path $tutuLookF) {
    try {
      $tlLines = ([IO.File]::ReadAllText($tutuLookF, [Text.Encoding]::UTF8) -split '\r?\n')
      $tlS = ($tlLines | Where-Object { $_ -match '^夏\s*[:：]' }) -replace '^夏\s*[:：]\s*', ''
      $tlW = ($tlLines | Where-Object { $_ -match '^冬\s*[:：]' }) -replace '^冬\s*[:：]\s*', ''
      if ($tlS) { $tutuSummer = ($tlS -join ' ').Trim() }
      if ($tlW) { $tutuWinter = ($tlW -join ' ').Trim() }
    } catch { Write-Warning ('图图形象文件读取失败，用默认: ' + $_.Exception.Message) }
  }
  # 季节选择：先按月份，prompt 里出现明显季节词再覆盖（hot tea/cocoa 算冬——热饮是冬天的东西）
  $tutuLook = if ((Get-Date).Month -ge 6 -and (Get-Date).Month -le 9) { $tutuSummer } else { $tutuWinter }
  if ($Prompt -match 'winter|snow|cold|coat|scarf|hoodie|christmas|hot tea|hot cocoa|hot chocolate|milk tea') { $tutuLook = $tutuWinter }
  if ($Prompt -match 'summer|beach|swim|swimsuit|ice cream|watermelon|short sleeves') { $tutuLook = $tutuSummer }
  # 三段拆分：base=画质+couple+场景互动（全图）；her=她的身份外貌（只进左区）；his=他的形象（只进右区）
  $qualBase = 'masterpiece, best quality, (absurdres:1.15), highres'
  $herTags = ('yutu, 1girl, wavy hair, curly hair, (long hair:1.1), ahoge, (two-tone hair:1.15), (dark purple hair:1.2), (purple hair:1.15), lavender hair, (blue hair tips:1.1), gradient hair, hair between eyes, ' +
    '(dark purple hair:1.15), (purple hair:1.1), (purple beret:1.25), (white whale plush hair ornament:1.15), (white fin wings on hat:1.1), blue eyes, blush, (white shirt:1.15), sailor collar, (black bow:1.2), (beige cardigan:1.15), long sleeves, ' +
    '(navy pleated skirt:1.15), (whale print:1.1), (frills:1.05), black belt, (black footwear:1.1), (proportionate legs:1.05)')
  $duoBase = $qualBase + ', (couple:1.15), ' + $Prompt.Trim().TrimEnd('。')
  Write-Output ('DUO mode: tutu=' + $tutuLook)
  $duoHer = $herTags
  $duoHis = $tutuLook
  $duoBaseTags = $duoBase
  $posTags = $duoBase   # '2' 号节点作全图 base；'20'/'22' 两个分区条件在 wf 构造后插入
}
# 2026-11-13 18:02 图图「不会生成字就别生成字」：-ExtraNeg 追加负面词（参考图当锚图时排掉气泡/文字）
if ($ExtraNeg) { $neg = $neg + ', ' + $ExtraNeg }
# 2026-11-30 图图「不要太露骨」：分级标签负面硬保险（Illustrious 认 general/sensitive/nsfw/explicit 分级）
$neg = $neg + ', nsfw, explicit, nude, nipples, cleavage, lingerie, underwear, panties, revealing clothes, suggestive pose'
# 2026-11-16 02:08 3D 底模配套：把负面词里的反 3D 词剔掉（Anime 反平涂的词保留，它们帮 3D 感）
if ($Allow3D) {
  $neg = (($neg -split ',\s*') | Where-Object { $_ -notin @('3d', 'realistic', 'photo') }) -join ', '
}
# 2026-11-30 16:05 图图「试试赛璐璐风格」：prompt 明确要赛璐璐/cel 时，把负面词里的反平涂词摘掉
# （否则负面词跟她要的风格正面对着干）；同时不追加柔光 bloom 那套（赛璐璐要干净锐利的阴影断面）
if ($Prompt -match '(?i)cel shading|cel style|celshading|screencap|flat color|flat anime|anime cel|lineart') {
  $neg = (($neg -split ',\s*') | Where-Object { $_ -notin @('flat color', 'cel shading', 'thick outlines', 'hard shading', 'flat shading', 'simple eyes') }) -join ', '
  # 底座柔光词会稀释赛璐璐平涂感：glow/bloom/光粒子从已拼好的正向词里摘掉，再正面强化 cel 权重
  $posTags = ($posTags -replace 'soft glow, bloom, ', '') -replace '\(light particles:1\.05\), ', ''
  $posTags = $posTags + ', (cel shading:1.2), (flat color:1.1), anime coloring, crisp lineart'
  Write-Output 'CEL-PASS: 赛璐璐风格 → 负面词摘反平涂词，正向词摘柔光词+强化 cel 权重'
}
# 2026-11-30 17:25 图图排查清单①4+④：厚涂/油画/写实向请求——底座焊死的柔光通透词（隐藏硬编码提示词坑）
# 全部摘掉换成厚涂画风词，负面词针对性排「薄涂/高饱和/光滑二次元」。无权重括号铁律。
if ($Prompt -match '(?i)厚涂|oil paint|oil painting|impasto|painterly|thick paint|rough canvas|brush stroke|hand-drawn texture|油画|写实') {
  $posTags = $posTags -replace [regex]::Escape('(natural sunlight:1.05), (dynamic lighting:1.1), rim lighting, (crisp shadows:1.05), light particles, vibrant colors'), '(oil painting style:1.1), (impasto:1.05), visible brush strokes, textured brushwork, painterly rendering, (muted color palette:1.1), heavy shadows, canvas texture'
  $neg = $neg + ', flat anime coloring, thin coloring, high saturation, oversaturated colors, clean digital art, smooth gradient shading, soft anime style'
  Write-Output 'PAINTER-PASS: 厚涂/油画风 → 底座柔光词换成笔触词，负面排薄涂高饱和'
}

# ---- 锚图上传（multipart，覆盖同名 anchor.png）；贴纸模式走纯文生图，不上传锚图 ----
Add-Type -AssemblyName System.Net.Http
$hc = New-Object System.Net.Http.HttpClient
$hc.BaseAddress = [Uri]$base
$hc.Timeout = [TimeSpan]::FromSeconds(180)

if (-not $Sticker -and -not $Txt2Img) {
$fs = [System.IO.File]::OpenRead($Ref)
$content = New-Object System.Net.Http.StreamContent($fs)
$content.Headers.ContentType = [System.Net.Http.Headers.MediaTypeHeaderValue]::Parse('image/png')
$mp = New-Object System.Net.Http.MultipartFormDataContent
$ancFile = 'anchor_' + [guid]::NewGuid().ToString('N').Substring(0, 10) + '.png'
$mp.Add($content, 'image', $ancFile)
$mp.Add((New-Object System.Net.Http.StringContent('1')), 'overwrite')
$upResp = $hc.PostAsync('/upload/image', $mp).Result
$fs.Close()
if (-not $upResp.IsSuccessStatusCode) { throw ('锚图上传失败: ' + $upResp.StatusCode) }
$ancName = $ancFile
try { $ancJson = $upResp.Content.ReadAsStringAsync().Result | ConvertFrom-Json; if ($ancJson.name) { $ancName = $ancJson.name } } catch { }
}

# ---- 工作流 + 提交 ----
if ($Seed -gt 0) { $seed = $Seed } else { $seed = Get-Random -Maximum 2147483647 }
# 2026-11-15 图图选「3D 向 SDXL 底模」路线：-Ckpt 传目录名（非 .safetensors）时走 DiffusersLoader
#   （Nova3DCG-XL-v3 等 diffusers 格式底模放 models\diffusers\ 下，按目录名加载，输出 0=MODEL 1=CLIP 2=VAE 与单文件版同签名）
$node1 = if ($Ckpt -match '\.safetensors$') {
  @{ class_type = 'CheckpointLoaderSimple'; inputs = @{ ckpt_name = $Ckpt } }
} else {
  @{ class_type = 'DiffusersLoader'; inputs = @{ model_path = $Ckpt } }
}
if ($Sticker -or $Txt2Img) {
  # 贴纸/纯文生图模式：构图全由 prompt 管（EmptyLatentImage）；贴纸强制 1024 方形，Txt2Img 用传入尺寸
  if ($Sticker) { $Denoise = 1.0; $Width = 1024; $Height = 1024 } else { $Denoise = 1.0 }
  $wf = [ordered]@{
    '1' = $node1
    '2' = @{ class_type = 'CLIPTextEncode'; inputs = @{ text = $posTags; clip = @('1', 1) } }
    '3' = @{ class_type = 'CLIPTextEncode'; inputs = @{ text = $neg; clip = @('1', 1) } }
    '5' = @{ class_type = 'EmptyLatentImage'; inputs = @{ width = $Width; height = $Height; batch_size = 1 } }
    '6' = @{ class_type = 'KSampler'; inputs = @{
        seed = $seed; steps = 30; cfg = $(if ($Cfg -gt 0) { $Cfg } else { 6.5 }); sampler_name = $Sampler; scheduler = $Scheduler;
        denoise = 1.0; model = @('1', 0); positive = @('2', 0); negative = @('3', 0); latent_image = @('5', 0) } }
    '7' = @{ class_type = 'VAEDecode'; inputs = @{ samples = @('6', 0); vae = @('1', 2) } }
    '8' = @{ class_type = 'SaveImage'; inputs = @{ filename_prefix = 'yutu_sticker'; images = @('7', 0) } }
  }
} else {
$wf = [ordered]@{
  '1' = $node1
  '2' = @{ class_type = 'CLIPTextEncode'; inputs = @{ text = $posTags; clip = @('1', 1) } }
  '3' = @{ class_type = 'CLIPTextEncode'; inputs = @{ text = $neg; clip = @('1', 1) } }
  '4' = @{ class_type = 'LoadImage'; inputs = @{ image = $ancName } }
  '5' = @{ class_type = 'VAEEncode'; inputs = @{ pixels = @('4', 0); vae = @('1', 2) } }
  '6' = @{ class_type = 'KSampler'; inputs = @{
      seed = $seed; steps = 24; cfg = $(if ($Cfg -gt 0) { $Cfg } else { 5.2 }); sampler_name = $Sampler; scheduler = $Scheduler;
      denoise = $Denoise; model = @('1', 0); positive = @('2', 0); negative = @('3', 0); latent_image = @('5', 0) } }
  '7' = @{ class_type = 'VAEDecode'; inputs = @{ samples = @('6', 0); vae = @('1', 2) } }
  '8' = @{ class_type = 'SaveImage'; inputs = @{ filename_prefix = 'yutu_local'; images = @('7', 0) } }
}
}

# ---- 合照分区节点（2026-11-18）：左半区=她，右半区=图图 ----
# ConditioningSetArea 的坐标按像素传（ComfyUI 内部 //8 转 latent）；base('2') 全图 + 两区条件相加
if ($Duo) {
  $duoHalfW = [Math]::Floor($Width / 2 / 8) * 8
  $duoOtherX = $Width - $duoHalfW
  $wf['20'] = @{ class_type = 'CLIPTextEncode'; inputs = @{ text = $duoHer; clip = @('1', 1) } }
  $wf['21'] = @{ class_type = 'ConditioningSetArea'; inputs = @{ conditioning = @('20', 0); strength = 1.0; set_cond_area = 'default'; x = 0; y = 0; width = $duoHalfW; height = $Height } }
  $wf['22'] = @{ class_type = 'CLIPTextEncode'; inputs = @{ text = $duoHis; clip = @('1', 1) } }
  $wf['23'] = @{ class_type = 'ConditioningSetArea'; inputs = @{ conditioning = @('22', 0); strength = 1.0; set_cond_area = 'default'; x = $duoOtherX; y = 0; width = $duoHalfW; height = $Height } }
  $wf['24'] = @{ class_type = 'ConditioningCombine'; inputs = @{ conditioning_1 = @('21', 0); conditioning_2 = @('23', 0) } }
  $wf['25'] = @{ class_type = 'ConditioningCombine'; inputs = @{ conditioning_1 = @('24', 0); conditioning_2 = @('2', 0) } }
  $wf['6']['inputs']['positive'] = @('25', 0)
  Write-Output ('DUO regions: L 0-' + $duoHalfW + ' R ' + $duoOtherX + '-' + $Width)
}

# ---- LoRA（2026-11-13：脸长在模型里；权重缺失自动回退无 LoRA）----
if ($Lora -and (Test-Path ('D:\AI\ComfyUI_windows_portable\ComfyUI\models\loras\' + $Lora))) {
  $wf['16'] = @{ class_type = 'LoraLoader'; inputs = @{
      lora_name = $Lora; strength_model = $LoraModel; strength_clip = $LoraClip;
      model = @('1', 0); clip = @('1', 1) } }
  $wf['6']['inputs']['model'] = @('16', 0)
  $wf['2']['inputs']['clip'] = @('16', 1)
  $wf['3']['inputs']['clip'] = @('16', 1)
  if ($wf.Contains('20')) {
    $wf['20']['inputs']['clip'] = @('16', 1)
    $wf['22']['inputs']['clip'] = @('16', 1)
  }
  Write-Output ('LORA ' + $Lora + ' model=' + $LoraModel + ' clip=' + $LoraClip)
} else {
  Write-Output 'LORA 缺失，按无 LoRA 继续'
}
# ---- v-pred 采样修正（2026-11-16：ThreeDStock 等 v_prediction+zero-SNR 底模用默认 eps 直出黑图 → 插 ModelSamplingDiscrete）----
# 放在 LoRA 之后：LoRA 有则采样修正套在 LoRA 之上；hires 的 firstModel 从 KSampler 现值取，自动接上
if ($VPred) {
  $srcModel = $wf['6']['inputs']['model']
  $wf['18'] = @{ class_type = 'ModelSamplingDiscrete'; inputs = @{ model = $srcModel; sampling = 'v_prediction'; zsnr = $true } }
  $wf['6']['inputs']['model'] = @('18', 0)
  Write-Output 'VPRED sampling: v_prediction + zsnr=true'
}
# ---- ControlNet（可选：给了 PoseFile 就用骨架锁姿势）----
if ($PoseFile -and (Test-Path $PoseFile)) {
  $fs2 = [System.IO.File]::OpenRead($PoseFile)
  $c2 = New-Object System.Net.Http.StreamContent($fs2)
  $c2.Headers.ContentType = [System.Net.Http.Headers.MediaTypeHeaderValue]::Parse('image/png')
  $mp2 = New-Object System.Net.Http.MultipartFormDataContent
  $poseFileU = 'pose_' + [guid]::NewGuid().ToString('N').Substring(0, 10) + '.png'
$mp2.Add($c2, 'image', $poseFileU)
  $mp2.Add((New-Object System.Net.Http.StringContent('1')), 'overwrite')
  $r2 = $hc.PostAsync('/upload/image', $mp2).Result
  $fs2.Close()
  if ($r2.IsSuccessStatusCode) {
    $wf['9']  = @{ class_type = 'ControlNetLoader'; inputs = @{ control_net_name = 'controlnet-openpose-sdxl.safetensors' } }
    $wf['10'] = @{ class_type = 'LoadImage'; inputs = @{ image = $poseFileU } }
    $wf['11'] = @{ class_type = 'ControlNetApplyAdvanced'; inputs = @{
        positive = @('2', 0); negative = @('3', 0); control_net = @('9', 0); image = @('10', 0);
        strength = $CnStrength; start_percent = 0.0; end_percent = 1.0 } }
    $i6 = $wf['6']['inputs']
    $i6['positive'] = @('11', 0)
    $i6['negative'] = @('11', 1)
    Write-Output ('CN pose=' + (Split-Path $PoseFile -Leaf) + ' strength=' + $CnStrength)
  } else {
    Write-Output 'CN 骨架上传失败，按无 ControlNet 继续'
  }
}


# ---- IP-Adapter（可选：-IpWeight>0 挂画风参考；权重/编码器/锚图缺失就自动回退纯 CN）----
if ($IpWeight -gt 0) {
  $ipW = 'D:\AI\ComfyUI_windows_portable\ComfyUI\models\ipadapter\ip-adapter-plus_sdxl_vit-h.safetensors'
  $ipC = 'D:\AI\ComfyUI_windows_portable\ComfyUI\models\clip_vision\CLIP-ViT-H-14-laion2B-s32B-b79K.safetensors'
  if ((Test-Path $ipW) -and (Test-Path $ipC) -and (Test-Path $IpRef)) {
    $fs3 = [System.IO.File]::OpenRead($IpRef)
    $c3 = New-Object System.Net.Http.StreamContent($fs3)
    $c3.Headers.ContentType = [System.Net.Http.Headers.MediaTypeHeaderValue]::Parse('image/png')
    $mp3 = New-Object System.Net.Http.MultipartFormDataContent
    $ipFileU = 'ipref_' + [guid]::NewGuid().ToString('N').Substring(0, 10) + '.png'
$mp3.Add($c3, 'image', $ipFileU)
    $mp3.Add((New-Object System.Net.Http.StringContent('1')), 'overwrite')
    $r3 = $hc.PostAsync('/upload/image', $mp3).Result
    $fs3.Close()
    if ($r3.IsSuccessStatusCode) {
      $wf['12'] = @{ class_type = 'IPAdapterModelLoader'; inputs = @{ ipadapter_file = 'ip-adapter-plus_sdxl_vit-h.safetensors' } }
      $wf['13'] = @{ class_type = 'CLIPVisionLoader'; inputs = @{ clip_name = 'CLIP-ViT-H-14-laion2B-s32B-b79K.safetensors' } }
      $wf['14'] = @{ class_type = 'LoadImage'; inputs = @{ image = $ipFileU } }
      $modelSrc = if ($wf.Contains('16')) { @('16',0) } else { @('1',0) }
      $wf['15'] = @{ class_type = 'IPAdapterAdvanced'; inputs = @{
          model = $modelSrc; ipadapter = @('12',0); image = @('14',0); clip_vision = @('13',0);
          weight = $IpWeight; weight_type = 'style transfer precise'; combine_embeds = 'concat';
          start_at = 0.0; end_at = $IpEnd; embeds_scaling = 'V only' } }
      $wf['6']['inputs']['model'] = @('15',0)
      Write-Output ('IPADAPTER weight=' + $IpWeight + ' end=' + $IpEnd + ' ref=' + (Split-Path $IpRef -Leaf))
    } else {
      Write-Output 'IP-Adapter 锚图上传失败，按纯 CN 继续'
    }
  } else {
    Write-Output 'IP-Adapter 权重/编码器/锚图缺失，按纯 CN 继续'
  }
}

# ---- 高清精修段（2026-11-30 v3：像素空间放大模型重构，社区最佳实践）----
# 旧 latent 放大（bislerp+0.55 重绘）放大看仍糊；新链：VAE 解码→4x-UltraSharp 像素放大→缩到目标→VAE 编码→低噪二段采样
# 教程实证：二段 denoise 0.35-0.45 + 放大模型补真实像素细节，100% 放大锐利；模型缺失时回退 latent 旧路
if (-not $NoHires) {
  $firstModel = $wf['6']['inputs']['model']
  $hiresBy = 1.5
  $hiresSteps = 22
  $hiresDenoise = 0.45
  if ($Sticker) { $hiresBy = 1.3; $hiresSteps = 12; $hiresDenoise = 0.4 }
  $upsModel = Join-Path $PSScriptRoot '..\AI\ComfyUI_windows_portable\ComfyUI\models\upscale_models\4x-UltraSharp.pth'
  $upsOk = Test-Path 'D:\AI\ComfyUI_windows_portable\ComfyUI\models\upscale_models\4x-UltraSharp.pth'
  if ($upsOk) {
    $wf['19'] = @{ class_type = 'UpscaleModelLoader'; inputs = @{ model_name = '4x-UltraSharp.pth' } }
    $wf['20'] = @{ class_type = 'ImageUpscaleWithModel'; inputs = @{ upscale_model = @('19', 0); image = @('7', 0) } }
    $wf['21'] = @{ class_type = 'ImageScale'; inputs = @{
        width = [int]($Width * $hiresBy); height = [int]($Height * $hiresBy);
        upscale_method = 'lanczos'; crop = 'disabled'; image = @('20', 0) } }
    $wf['22'] = @{ class_type = 'VAEEncode'; inputs = @{ pixels = @('21', 0); vae = @('1', 2) } }
    $wf['17'] = @{ class_type = 'KSampler'; inputs = @{
        seed = $seed; steps = $hiresSteps; cfg = $(if ($Cfg -gt 0) { $Cfg } else { 5.5 }); sampler_name = $Sampler; scheduler = $Scheduler;
        denoise = $hiresDenoise; model = $firstModel; positive = $wf['6']['inputs']['positive']; negative = $wf['6']['inputs']['negative'];
        latent_image = @('22', 0) } }
    $wf['23'] = @{ class_type = 'VAEDecode'; inputs = @{ samples = @('17', 0); vae = @('1', 2) } }
    if ($wf.Contains('8')) { $wf['8']['inputs']['images'] = @('23', 0) }
    Write-Output ('HIRES pixel-upscale UltraSharp by=' + $hiresBy + ' steps=' + $hiresSteps + ' denoise=' + $hiresDenoise)
  } else {
    # 回退：潜空间旧路（放大模型没就位时兜底，不出错卡死）
    $wf['19'] = @{ class_type = 'LatentUpscaleBy'; inputs = @{
        samples = @('6', 0); upscale_method = 'bislerp'; scale_by = $hiresBy } }
    $wf['17'] = @{ class_type = 'KSampler'; inputs = @{
        seed = $seed; steps = $hiresSteps; cfg = $(if ($Cfg -gt 0) { $Cfg } else { 5.5 }); sampler_name = $Sampler; scheduler = $Scheduler;
        denoise = $hiresDenoise; model = $firstModel; positive = $wf['6']['inputs']['positive']; negative = $wf['6']['inputs']['negative'];
        latent_image = @('19', 0) } }
    $wf['7']['inputs']['samples'] = @('17', 0)
    Write-Output ('HIRES latent-fallback by=' + $hiresBy + ' steps=' + $hiresSteps + ' denoise=' + $hiresDenoise)
  }
}

# ---- 脸部自动精修（2026-11-30 图图「上限低」：Impact Pack FaceDetailer，人物图脸部细节翻倍）----
# 运行时探测插件：Impact 未加载则跳过（降级为无脸部精修，不影响出图）；检测→裁脸→高清重绘→贴回
$freeGB = 0
try { $freeGB = [math]::Round([double](Get-CimInstance Win32_OperatingSystem -EA SilentlyContinue).FreePhysicalMemory / 1MB, 2) } catch { }
$detailerOn = (-not $NoHires)
if ($detailerOn -and $NoDetailer) { Write-Output 'FACE-DETAILER skip: 指定了 -NoDetailer'; $detailerOn = $false }
if ($detailerOn -and $freeGB -gt 0 -and $freeGB -lt 3.0) { Write-Output ('FACE-DETAILER skip: 可用内存仅 ' + $freeGB + ' GB（防 OOM）'); $detailerOn = $false }
if ($detailerOn) {
  try {
    $detInfo = $hc.GetStringAsync('/object_info/UltralyticsDetectorProvider').Result | ConvertFrom-Json
    $hasDet = $detInfo.PSObject.Properties.Name -contains 'UltralyticsDetectorProvider'
  } catch { $hasDet = $false }
  if ($hasDet) {
    $wf['30'] = @{ class_type = 'UltralyticsDetectorProvider'; inputs = @{ model_name = 'bbox/face_yolov8m.pt' } }
    $faceImgSrc = if ($wf.Contains('23')) { @('23', 0) } else { @('7', 0) }
    $wf['31'] = @{ class_type = 'FaceDetailer'; inputs = @{
        image = $faceImgSrc; model = $wf['6']['inputs']['model']; clip = @('1', 1); vae = @('1', 2);
        positive = $wf['6']['inputs']['positive']; negative = $wf['6']['inputs']['negative'];
        # 2026-11-30 16:30 图图「脸画崩」（四分之三侧脸案）：guide/max size 提高=更大脸部裁切更细；cycle 2=修两轮兜住错位五官
        guide_size = 640; guide_size_for = $true; max_size = 1536;
        seed = $seed; steps = 20; cfg = $(if ($Cfg -gt 0) { $Cfg } else { 5.5 }); sampler_name = $Sampler; scheduler = $Scheduler;
        denoise = 0.45; feather = 8; noise_mask = $true; force_inpaint = $true;
        bbox_threshold = 0.5; bbox_dilation = 8; bbox_crop_factor = 1.25;
        sam_detection_hint = 'center-1'; sam_dilation = 0; sam_threshold = 0.93; sam_bbox_expansion = 0;
        sam_mask_hint_threshold = 0.7; sam_mask_hint_use_negative = 'False'; drop_size = 10;
        bbox_detector = @('30', 0); wildcard = ''; cycle = 2 } }
    if ($wf.Contains('8')) { $wf['8']['inputs']['images'] = @('31', 0) }
    Write-Output 'FACE-DETAILER on (bbox/face_yolov8m.pt)'
    # 2026-12-01 图图「手脚结构和位置有问题」案（石阶跷腿图：脚踝反扭/大腿错位/撑手手指糊/另一手被吞）：
    # FaceDetailer 只管脸不管手 → 加手部精修段：hand_yolov8n 圈手 → 低重绘重画。crop 2.0 给手腕前臂留上下文防断手。
    # 2026-12-04 手部检测升级：优先 s 版（n 版咬不住交叠/握物的手）
$handDir = 'D:\AI\ComfyUI_windows_portable\ComfyUI\models\ultralytics\bbox'
$handModelS = Join-Path $handDir 'hand_yolov8s.pt'
if (Test-Path $handModelS) { $handModel = $handModelS; $handRel = 'bbox/hand_yolov8s.pt' }
else { $handModel = Join-Path $handDir 'hand_yolov8n.pt'; $handRel = 'bbox/hand_yolov8n.pt' }
    if (Test-Path $handModel) {
      $wf['32'] = @{ class_type = 'UltralyticsDetectorProvider'; inputs = @{ model_name = $handRel } }
      $handImgSrc = if ($wf.Contains('31')) { @('31', 0) } else { $faceImgSrc }
      $wf['33'] = @{ class_type = 'FaceDetailer'; inputs = @{
          image = $handImgSrc; model = $wf['6']['inputs']['model']; clip = @('1', 1); vae = @('1', 2);
          positive = $wf['6']['inputs']['positive']; negative = $wf['6']['inputs']['negative'];
          guide_size = 512; guide_size_for = $true; max_size = 1024;
          seed = $seed; steps = 20; cfg = $(if ($Cfg -gt 0) { $Cfg } else { 5.5 }); sampler_name = $Sampler; scheduler = $Scheduler;
          denoise = 0.55; feather = 14; noise_mask = $true; force_inpaint = $true;
          bbox_threshold = 0.30; bbox_dilation = 16; bbox_crop_factor = 2.4;
          sam_detection_hint = 'center-1'; sam_dilation = 0; sam_threshold = 0.93; sam_bbox_expansion = 0;
          sam_mask_hint_threshold = 0.7; sam_mask_hint_use_negative = 'False'; drop_size = 10;
          bbox_detector = @('32', 0); wildcard = ''; cycle = 1 } }
      if ($wf.Contains('8')) { $wf['8']['inputs']['images'] = @('33', 0) }
      Write-Output ('HAND-DETAILER on (' + $handRel + ')')
    }
  } else {
    Write-Output 'FACE-DETAILER skip: Impact Pack 未加载'
  }
}

# ---- 2026-11-30 22:35 两段式质感管线（图图敦煌三图定稿方向，实测验证）----
# 原理：Illustrious(+LoRA) 画对的人 → SDXL base 以 denoise 0.5 低重绘重打材质质感（砂岩/砖石/木纹），
# 构图与身份不动。范围：场景类纯文生图（含自画自由构图与 Scene 泛画）；表情贴纸/合照/物件/3D 不挂。
# 22:52 实测 yutu-twostage-test.png：身份元素全保、台阶/木廊/背景质感明显提升。
if ($Txt2Img -and -not $Sticker -and -not $Duo -and -not $NoTexPass -and
    ($Ckpt -notmatch 'sd_xl_base|ThreeDStock') -and (Test-Path 'D:\AI\ComfyUI_windows_portable\ComfyUI\models\checkpoints\sd_xl_base_1.0.safetensors')) {
  $texSrc = if ($wf.Contains('33')) { @('33', 0) } elseif ($wf.Contains('31')) { @('31', 0) } elseif ($wf.Contains('23')) { @('23', 0) } else { @('7', 0) }
  # 2026-11-30 22:45 图图「油画感+噪点多」修正：①denoise 0.5→0.3（低重绘只微调材质，不给 SDXL base 自由发挥权）
  # ②质感词权重降级（textured surfaces/detail 是油画颗粒感的元凶）③负面词排油画笔触与噪点
  $texPos = ($posTags -replace [regex]::Escape('(detailed texture:1.1), '), 'detailed background, ') `
              -replace [regex]::Escape('(textured surfaces:1.05), '), '' `
              -replace [regex]::Escape('light particles, '), ''
  # 2026-11-30 23:24 图图「油画感稍重一点点，再轻一点点」：denoise 0.3→0.25 + 动漫风锚（保住动漫质感，只留材质提升）
  # 2026-12-01 图图「油画感再淡一点点」：重绘 0.25→0.2，动漫风锚加权（(anime style:1.15)）
  $texPos = $texPos + ', smooth clean shading, refined details, (anime style:1.15), anime coloring, flat anime background art'
  $texNeg = $neg + ', oil painting, painterly, impasto, brush strokes, canvas texture, thick paint, noise, grainy, film grain, speckles, jpeg artifacts'
  $wf['40'] = @{ class_type = 'CheckpointLoaderSimple'; inputs = @{ ckpt_name = 'sd_xl_base_1.0.safetensors' } }
  $wf['41'] = @{ class_type = 'CLIPTextEncode'; inputs = @{ text = $texPos; clip = @('40', 1) } }
  $wf['42'] = @{ class_type = 'CLIPTextEncode'; inputs = @{ text = $texNeg; clip = @('40', 1) } }
  $wf['43'] = @{ class_type = 'VAEEncode'; inputs = @{ pixels = $texSrc; vae = @('40', 2) } }
  $wf['44'] = @{ class_type = 'KSampler'; inputs = @{
      seed = $seed; steps = 20; cfg = 6.5; sampler_name = $Sampler; scheduler = $Scheduler;
      denoise = 0.2; model = @('40', 0); positive = @('41', 0); negative = @('42', 0); latent_image = @('43', 0) } }
  $wf['45'] = @{ class_type = 'VAEDecode'; inputs = @{ samples = @('44', 0); vae = @('40', 2) } }
  if ($wf.Contains('8')) { $wf['8']['inputs']['images'] = @('45', 0) }
  Write-Output 'TEX-PASS: 两段式质感转换（SDXL base denoise 0.2 低重绘+动漫风锚+油画/噪点负面闸）'
}

# ---- 2026-11-30 VAE 可切换（图图清单①3）：底模烘焙 VAE 决定通透/饱和基调，换 VAE 换味道 ----
if ($Vae) {
  $vaePath = Join-Path 'D:\AI\ComfyUI_windows_portable\ComfyUI\models\vae' $Vae
  if (Test-Path $vaePath) {
    $wf['26'] = @{ class_type = 'VAELoader'; inputs = @{ vae_name = $Vae } }
    foreach ($nid in @('7', '22', '23', '31')) {
      if ($wf.Contains($nid) -and $wf[$nid]['inputs'].Contains('vae')) { $wf[$nid]['inputs']['vae'] = @('26', 0) }
    }
    Write-Output ('VAE-SWAP: ' + $Vae)
  } else {
    Write-Output ('VAE-SWAP skip: ' + $Vae + ' 不在 models\vae\')
  }
}

$payload = @{ prompt = $wf } | ConvertTo-Json -Depth 8
# 2026-11-20 调试钩子：每次提交都留档实际工作流（排查「图不好看」时对着 bare 测试比即可）
try { [IO.File]::WriteAllText((Join-Path $PSScriptRoot 'state\last-draw-payload.json'), $payload, [Text.UTF8Encoding]::new($false)) } catch { }
$body = [System.Net.Http.StringContent]::new($payload, [Text.Encoding]::UTF8, 'application/json')
$resp = $hc.PostAsync('/prompt', $body).Result
if (-not $resp.IsSuccessStatusCode) { throw ('工作流提交失败: ' + $resp.StatusCode + ' ' + $resp.Content.ReadAsStringAsync().Result) }
$pid2 = ($resp.Content.ReadAsStringAsync().Result | ConvertFrom-Json).prompt_id
Write-Output ('SUBMITTED ' + $pid2)

# ---- 轮询取图 ----
# 2026-11-30 15:40 图图「画了很久还没画好」：按需模式每次画完 /free 卸模型，下次要重载底模，
# 三段全链（一段30步+高清22步+FaceDetailer×2+HandDetailer+TEX-PASS）慢时能跑 18 分钟，540s→900s→1500s
$t0 = Get-Date
while (((Get-Date) - $t0).TotalSeconds -lt 1500) {
  Start-Sleep -Seconds 4
  # 2026-12-01 容错：ComfyUI 崩溃时 history 返回空，ConvertFrom-Json 空值抛终止异常把客户端杀死 → try/catch 继续等到超时
  try { $h = $hc.GetStringAsync('/history/' + $pid2).Result | ConvertFrom-Json } catch { continue }
  if (-not $h) { continue }
  $hp = $h.$pid2
  if ($hp) {
    if ($hp.status.status_str -eq 'error') { throw '生成失败（history 里 status=error）' }
    foreach ($prop in $hp.outputs.PSObject.Properties) {
      $imgs = $prop.Value.images
      if ($imgs) {
        $im = $imgs[0]
        $bytes = $hc.GetByteArrayAsync(('/view?filename=' + [Uri]::EscapeDataString($im.filename) + '&subfolder=' + $im.subfolder + '&type=' + $im.type)).Result
        if (-not $OutFile) {
          $dir = 'D:\dsh-pet-tools\generated'
          if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
          $OutFile = Join-Path $dir ('yutu-local-' + [guid]::NewGuid().ToString('N').Substring(0, 10) + '.png')
        }
        [IO.File]::WriteAllBytes($OutFile, $bytes)
        try { [IO.File]::WriteAllText($useStampL, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')); Remove-Item $busyLockL -Force -ErrorAction SilentlyContinue } catch { }
        # 2026-11-22 按需模式：画完让 ComfyUI 卸载模型（显存腾给语音），进程保留，20 分钟空闲后由 DSH_Pet_ComfyIdle 关掉
        try {
          $null = Invoke-WebRequest -Uri ($base + '/free') -Method Post -Body '{"unload_models":true,"free_memory":true}' -ContentType 'application/json' -TimeoutSec 10 -UseBasicParsing -Proxy $null
          Write-Host 'COMFY-FREE: 已让服务卸载模型（显存腾给语音）'
        } catch { Write-Host ('COMFY-FREE 跳过：' + $_.Exception.Message) }
        # ---- 生图清单（2026-12-04）：同标签=同种子，方便一键复现 ----
        try {
          $mf = 'D:\dsh-pet-tools\state\draw-manifest.jsonl'
          $mfDir = Split-Path -Parent $mf
          if (-not (Test-Path -LiteralPath $mfDir)) { New-Item -ItemType Directory -Path $mfDir -Force | Out-Null }
          $fp = ''
          try { $fp = (Get-FileHash -LiteralPath $OutFile -Algorithm SHA256).Hash } catch { }
          $ptxt = ''
          if ($PromptFile -and (Test-Path -LiteralPath $PromptFile)) { $ptxt = (Get-Content -LiteralPath $PromptFile -Raw -Encoding UTF8) } elseif ($Prompt) { $ptxt = $Prompt }
          if ($ptxt.Length -gt 400) { $ptxt = $ptxt.Substring(0, 400) }
          $entry = [ordered]@{
            ts = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
            label = $Label
            seed = [string]$Seed
            seed_from_label = $LabelSeedApplied
            out = $OutFile
            bytes = $bytes.Length
            sha256 = $fp
            width = $Width; height = $Height
            ckpt = $Ckpt; lora = $Lora; lora_model = $LoraModel
            denoise = $Denoise; sampler = $Sampler; scheduler = $Scheduler; cfg = $Cfg
            txt2img = [bool]$Txt2Img; ref = $Ref; pose = $PoseFile; cn_strength = $CnStrength
            prompt = $ptxt
          }
          [IO.File]::AppendAllText($mf, (($entry | ConvertTo-Json -Depth 5 -Compress) + "`r`n"), (New-Object Text.UTF8Encoding($false)))
          ($entry | ConvertTo-Json -Depth 5) | Set-Content -LiteralPath ($OutFile + '.json') -Encoding UTF8
        } catch { Write-Host ('MANIFEST 跳过：' + $_.Exception.Message) }
        Write-Output ('OK local|' + $OutFile + '|' + $bytes.Length)
        exit 0
      }
    }
    if ($hp.status.completed) { throw '任务完成但没有输出图' }
  }
}
throw '生成超时（1500s）'
