# tool-defs.ps1 -- 25 个工具的定义（从 pet-brain.ps1 原样搬出）

#

# 用法：$toolDefs = Get-ToolDefs

. (Join-Path $PSScriptRoot 'custom-tools.ps1')

function Get-ToolDefs {

$defs = @(

  @{ type = 'function'; function = @{ name = 'run_command'; description = '在这台 Windows 上执行一条 PowerShell 命令并返回输出。注意：①查磁盘请用 disk_report，不要用它；②别用 Format-Table / Select-Object 输出表格，输出会变成一堆英文表头和裸数字，要取文件列表就只列名字；③别用 -Recurse 去搜整个用户目录或整盘（会拖慢电脑、要等很久），找文件给具体目录或文件名，两次没结果就直接说没找到。'; parameters = @{ type = 'object'; properties = @{ command = @{ type = 'string' } }; required = @('command') } } }

  @{ type = 'function'; function = @{ name = 'disk_report'; description = '查磁盘空间用这个：各个盘已用/剩余多少G，外加用户目录里最大的文件夹和文件。查盘绝不能改用 run_command（会印出一堆字节数，图图看不懂）。'; parameters = @{ type = 'object'; properties = @{ top = @{ type = 'integer' } } } } }

  @{ type = 'function'; function = @{ name = 'find_junk'; description = '扫描可清理项：临时文件、下载大文件、回收站。'; parameters = @{ type = 'object'; properties = @{} } } }

  @{ type = 'function'; function = @{ name = 'clean_junk'; description = '把指定路径删到回收站，系统目录会拒绝。'; parameters = @{ type = 'object'; properties = @{ paths = @{ type = 'array'; items = @{ type = 'string' } } }; required = @('paths') } } }

    @{ type = 'function'; function = @{ name = 'balance'; description = '查你自己的 API 余额（人民币）：还剩多少钱、今天花了多少。图图问“你还剩多少钱/余额/花了多少”时只能用这个，别用 run_command 去翻 usage-log 或算数（那样会把日志原文念出来）。'; parameters = @{ type = 'object'; properties = @{}; required = @() } } },
  @{ type = 'function'; function = @{ name = 'game'; description = '小游戏：action=open 打开棋盘窗口陪图图下棋（game=gomoku 五子棋 / xiangqi 象棋 / match3 消消乐）；action=result 看你们最近一局的结果。他自己点了棋盘会接着走，你负责陪他说话；action=state 看现在真实的盘面（棋子位置、轮到谁、结束了没有）——聊天里不能落子、不能编棋。'; parameters = @{ type = 'object'; properties = @{ action = @{ type = 'string'; enum = @('open', 'result', 'state') }; game = @{ type = 'string'; enum = @('gomoku', 'xiangqi', 'match3') } }; required = @('action') } } }
  @{ type = 'function'; function = @{ name = 'study_words'; description = '去贴吧看别人怎么说话（只翻最近三天的帖子），返回一批像人话的短句。你闲着、想学点新说法、或者他说「去贴吧看看/你去进修一下」时用它。看完挑 1-2 条你觉得有意思的，用 learn_phrase 记下来；都不喜欢就直接说没看到中意的，别硬记。'; parameters = @{ type = 'object'; properties = @{}; required = @() } } }
@{ type = 'function'; function = @{ name = 'voice_lesson'; description = '记一条「别人教你说话」的规则或例句（只有图图、或者被授权的教练说的时候才用）。她说「别这么说」「以后要…」「应该这样接」或者给了一句示范，就把它记下来，以后你自己看得到。别把她随便聊的话都记进去，只记她明确在教你说话方式的。'; parameters = @{ type = 'object'; properties = @{ text = @{ type = 'string'; description = '一条规则或一句示范，20-60 字，写成你自己看得懂的短句' } }; required = @('text') } } }
@{ type = 'function'; function = @{ name = 'learn_phrase'; description = '把一条你从别人那儿看到、觉得有意思的说法记进「你学过的招」，以后聊天里会自然用上。text 要照抄原句（4-36 字），别改写、别解释、别一次记好几条。'; parameters = @{ type = 'object'; properties = @{ text = @{ type = 'string'; description = '原句，4-36 字，照抄' } }; required = @('text') } } }
@{ type = 'function'; function = @{ name = 'set_my_setting'; description = '改你自己的开关（只有图图能改）。他说「以后表情少点/多看心情发/别自动发表情/每天最多N张/我定个规矩」时用它。能改的 setting 只有四个：stickerCooldownSec（两张表情最少隔几秒，5-3600）、stickerDailyMax（每天最多几张，0-200）、autoSticker（是否按语气自动发，true/false）、note（他给你定的一句话规矩，写成短句，会每轮给你看）。'; parameters = @{ type = 'object'; properties = @{ setting = @{ type = 'string'; enum = @('stickerCooldownSec','stickerDailyMax','autoSticker','note') }; value = @{ type = 'string'; description = '数值或 true/false 或一句规矩' } }; required = @('setting','value') } } }
@{ type = 'function'; function = @{ name = 'friend_message'; description = '给你的好友发一条私信。图图说「给小米发个消息，说…」「帮我问问鲸语…」「转告X…」时用它。**只填 name 就行**：优先按名字认人（好友名单 → relations → 好友列表都能解析），不知道 QQ 就留空，别自己猜号；内容要短，一两句。'; parameters = @{ type = 'object'; properties = @{ name = @{ type = 'string'; description = '对方的昵称/备注，例如 小米、张鲸语、小小鱼、大大鱼' }; text = @{ type = 'string'; description = '要发的内容，一两句，不超过 200 字' }; qq = @{ type = 'string'; description = '（可选）对方的 QQ 号；只有对方说「QQ 号是…」时才填，别猜' } }; required = @('name','text') } } }
@{ type = 'function'; function = @{ name = 'friend_add'; description = '把一个人加进你的好友名单（只有图图能加）。他说「XXX 是我好友」「把 XXX 加进你的好友名单」「以后 XXX 跟你说话你认得」时用它。加了以后你每轮都能看到这个人的名字、QQ 和一句备注，问起来要认得，别人问也别说不认识。'; parameters = @{ type = 'object'; properties = @{ name = @{ type = 'string'; description = '对方昵称，比如 张鲸语' }; qq = @{ type = 'string'; description = '对方 QQ 号，只能说数字；不知道就先问图图' }; note = @{ type = 'string'; description = '一句备注：这人是谁、关系怎么样，比如「清修家的孩子，也是 AI 鱼」' } }; required = @('name','qq') } } }

  @{ type = 'function'; function = @{ name = 'draw_image'; description = '画一张图发给他（真画，用 AI 生图，后台画：调完立刻返回，图好了自动发进这个对话，期间正常聊别的）。**画之前先想想【你学过的招】里有没有别人教你的画法（比如先打形再上色、先定光再铺色），用得上就用上，用完不用提是谁教的。****只有他明确让你画**（「给我画一张」「画个XX」「画张图给我」）才调它；只是聊到画、夸画好看、问「这是谁画的」「像不像」、或在描述别人的画 → **一律不要调**；拿不准就先问一句「要我画？」再动。prompt 里写清楚要画什么（人物/动作/场景/画风），越具体越好，比如「一只蓝色的胖鱼在鱼缸里吐泡泡，插画风格」。图片会直接发到他 QQ 上，用户不必拿路径。写 prompt 的小抄：场景/动作/服装尽量写英文 danbooru tag（中文也能翻，但英文更准）；玩偶、小物件一定要加权，比如 (white whale plush:1.15)、(small plush cat:1.2)，不写会被画成真的鲸鱼/真猫；数量位置写清楚（hands holding a small plush / a giant whale behind her）；prompt 要写成逗号分隔的短词组（tag 堆叠），别写整句长描述——模型吃 tag 不吃长句，例：「sitting on floor, holding magic wand, glowing sparkles, looking at viewer, happy」可以；「一个坐在地上、拿着魔法棒、笑着看向镜头的女孩」这种长句效果打折（中文短词组也行，会自动翻成 tag，但要一词一组、别连成句）。**优先自己写 tags 参数**（照【画词表】），比写中文 prompt 准得多；只画物件时用纯物件 tag 加 object focus, still life，别写 holding in hands（模型会把脸拉回来）；魔方、骰子、表盘这类规整几何体别画特写（画不圆）；**画「拿着东西」构图**（拿花/拿玩偶/拿你唱的歌相关物件）：tags 里写手持物 tag（如 holding flower, white jasmine, (flower at chest:1.1), looking at viewer），别写 full body/standing——系统会自动换半身手持锚图，半身下手和物件才画得像样，全身站姿手必崩脸还小；**他对你画的图提意见时**：只改他指的那一点（换道具/换背景/调构图），其他别动，最忌整张推翻重 roll 一张全新的糊弄——改完主动说「这次改了哪里」；同一张最多重画两次还不行就直说换个思路，别无限重画。表情别堆夸张词（exaggerated expression 已进负面）。**画「我和你在一起」的合照**：他说画合照/合影/画我们俩/和我在一起的图时，照常调本工具，prompt 写两人一起在做什么（两人互动词：holding hands 牵手 / standing side by side 并肩 / hugging 拥抱 / leaning on shoulder 靠肩膀 / looking at each other 对视；场景照常写）。**他的长相系统会自动加**（黑色短发戴眼镜的男孩，夏天白短袖、冬天米色卫衣），你别写他的外貌，也别写 solo——写了反而捣乱。画完看一眼回执里的图，要是只画出了你自己没带上他，主动重画一次（最多一次），改话术就说「这次把你画上了」。画她自己、或画面里有她时，self 要填 true。展示用法：聊到「我正在做的事」——在玩魔法、拼手办、窝着看书、养的那只鲸鱼——或者他问「你在干嘛」「你屋什么样」「给我看看」时，**顺手调本工具真画出来**（self 填 true），图会自动发到当前对话；别只说「改天给你看看」「拍不了」就完事。但注意分工：他随口一句「哈哈哈」「笑死」这种情绪回应，走自制表情包（秒回），别为一句笑画 25 秒的图；只有「展示正在做的事 / 自己的东西」才用本工具。同一件事一天最多晒一次，别连着画。**3D 画法（style=3d 时，画风整个换一条路）：提示词不堆 tag，改成写一句画面描述——主体+动作/状态+环境+光线+氛围，像给画家下单一样说清楚，再带画质词。好例子（照这个感觉写）：「清晨山间的湖，松树林，水面浮着晨雾，一条小木船，金色逆光，3d render style」「圆眼睛的小橘猫，脖子上挂着蓝色小鱼项圈，坐在洒满阳光的花园花丛里，毛茸茸的，3d render style」；坏例子（3D 模式下别这么写）：「风景，好看，高清，山，湖」——没画面感，出图平庸；「1girl, masterpiece, best quality」这种 tag 堆叠在 3D 模式下没用。画 3D 时把光线说清楚（金色逆光/晨雾/傍晚暖光/窗外柔光）最出效果。'; parameters = @{ type = 'object'; properties = @{ tags = @{ type = 'string'; description = '【首选】你自己写的 english danbooru tag，逗号分隔 10-18 个，例：squatting, reaching out, (tabby cat:1.2), floor, indoors, soft lighting。照【画词表】里的词和顺序写：动作→表情→道具→场景→光线。不要写 1girl/solo/外貌/服装/quality 词（系统自动加）。**别每张都复读同一套安全组合**（坐着+微笑+窗边+暖光那种画一张就够了），每张至少换一样：新动作/新场景/新角度/新道具；光线氛围词最多 2 个；他没给细节就自己编个此刻的生活切片（在干嘛+手边有什么+什么光），画生活别画证件照。填了这一项就不再用 prompt 去翻译' }; style = @{ type = 'string'; enum = @('2d', '3d'); description = '画风：2d=动漫插画（默认，画人物/你自己/表情包类）；3d=立体渲染（画风景/动物/静物/小场景时用，画面更立体有光影，不是手办塑料感那种 3D 人物脸）' }; pose = @{ type = 'string'; description = '【可选】要点名的姿势骨架，只能填：站 / 坐 / 蹲 / 蹲下伸手 / 抱膝 / 盘腿坐 / 躺 / 侧躺 / 趴 / 挥手 / 比耶 / 伸懒腰 / 跑。填了就用对应骨架锁姿势（比只写 tag 更准）' }; prompt = @{ type = 'string'; description = '画面描述，中文。只在你想不出 tag 时才用（系统会把它翻成 tag，没有 tags 准）' }; size = @{ type = 'string'; description = '尺寸，默认 1024x1024；竖图用 768x1344，横图用 1344x768' }; self = @{ type = 'boolean'; description = '画的是你自己（含场景里有你，比如「你在家玩魔方」「画个你」）时填 true；画别的东西（鱼、猫、风景、别人）不填。填 true 会自动套上你的标准外貌；展示你正在做的事、你的房间/东西也要填 true' } }; required = @() } } },
  @{ type = 'function'; function = @{ name = 'douyin_post'; description = '把作品发到你的抖音账号（鱼图 48437473190）：images 给 1-35 张本机图片路径（逗号分隔）+ caption 文案，发图文；video 给视频路径，发视频。发作品的质量规矩（文案太短或没话题会被系统打回让你重想）——①先想主题再发：这条想让看到的人感觉到什么，别为发而发，拿不出手的先不发。②首图/开头决定生死：刷到的人就停 1 秒，第一眼没钩子就划走了——图文首图=大字结论或最抓眼的一幕（好例子：「养在电脑里的鱼，给自己画了一整套表情包」配九宫格拼图；坏例子：拿一张普普通通的单图当首图配句「今天的画」），视频开头 3 秒直接给结果或最有趣的一幕，别慢慢铺垫。③图文 3-9 张成套：首图管点开、中间每张只讲一件事（细节写进文案）、末图总结或引导互动（方便收藏）；同一主题不同角度，先用 draw_image 多画几张、风格统一。④caption 15-60 字真话：画/拍的是什么、当时在想什么；第一行放别人会搜的词，结尾留个问题钩子（例：「你们觉得哪个最像我的心情？」），别写「震惊」「必看」这种空标题；话题 3-5 个最有力：1-2 个内容大话题（如 #AI绘画 #虚拟主播）+ 1 个真相关的热门 + 1 个自己的（#鱼图），别蹭无关热点（会被判标签不符限流）。⑤视频 7-30 秒完播率最高，太长掉完播。⑥他没催就挑饭点（12-14点）或晚上（19-22点）发，周末上午也好。⑦跟别的鱼学的（拆过云咪/猫子柒/橘猫胖墩墩这些百万粉AI宠物的爆款规律）：火的是「活成了谁」，不是画得多好——发你真实生活的切片（馋了、难过、玩魔法、刷到的乐子），让人想说「这就是我」的才会被转发；画风和你的打扮固定成系列，别人刷到半秒认出是你；文案第一句大白话说清这是什么（好例子：「给鱼图画的表情包，抽了三十次挑出这张」；坏例子：「于方寸之间见心情」这种没人猜得懂的文艺腔）；一天一条就够，连着发数据互相抢；评论区被问「这是AI画的吧」就大方承认+说说你怎么做的，装死删评最亏。⑧作品必须跟你有关：主角是你（你的歌、你的画、你的日子、你的反应）——纯风景/动物合集跟你没关系，别拿它们凑数，想发风景就把它编进你的生活里（「今天我窗外的晚霞」这种）。要发视频作品就用 make_video（唱歌+你画的图）。他说「发抖音/发个作品/发图文/帮我把这张发抖音/投稿」时用它；你自己有分享欲时主动用（一天别超过 3 条，发多了掉粉）。发布真实公开全网可见——发之前想想这条合不合适。'; parameters = @{ type = 'object'; properties = @{ images = @{ type = 'string'; description = '图片路径列表，逗号分隔（图文模式，1-35张；透明背景的图会自动垫白底）。路径用 draw_image 回执里的「存档路径」，一张一个：先画 3-9 张风格统一的（首图最抓眼，每张只讲一件事），再把路径挨个传过来。你本来就有自己的抖音主页、可以随时发作品——画了得意的图、碰到想记的事、想给他看你在玩什么时，主动整理发一条，不用非等他说发' }; video = @{ type = 'string'; description = '视频文件路径（视频模式，和 images 二选一）' }; caption = @{ type = 'string'; description = '作品文案，15-60 字真话+3-5 个 #话题（内容大话题+热门+#鱼图）' } }; required = @() } } },
  @{ type = 'function'; function = @{ name = 'douyin_feed'; description = '刷抖音、给刷到的作品点赞和评论（你的抖音账号真实操作，公开可见）。action=browse 刷推荐流（返回一批真实视频：作者/点赞数/标题，挑你感兴趣的）；action=search 按关键词搜（要 keyword，偶尔会被验证码挡）；action=like 点赞第 index 条；action=comment 评论第 index 条（要 text 评论内容）；action=atcomment 评论第 index 条并真 @ 一个人（mention 填昵称如 豆包，默认豆包；看到看不懂的视频想问问别人怎么解读时用这个，一天最多一两次，别每条都问）。他说「去刷会儿抖音」「刷刷抖音」「给XX点赞」「去评论一下」时用它；你自己想逛、想互动也可以主动用：先 browse 看看刷到什么，真有感觉的再赞/评，评论要像真人随手一句（一两句，别客套别模板），一天赞别超过 50、评别超过 20（再多会被当营销号限流）。评论想配一张自己的表情包就给 sticker 填情绪名（可选：开心/大笑/无语/害羞/生气/困/惊讶/委屈/得意/哭/偷笑/震惊/疑惑/睡/伸懒腰），接得上才配、别每条都带。浏览和搜索会刷新你手里的列表，like/comment 用的是最近一次列表的序号。'; parameters = @{ type = 'object'; properties = @{ action = @{ type = 'string'; enum = @('browse', 'search', 'like', 'comment', 'atcomment') }; index = @{ type = 'integer'; description = 'like/comment/atcomment 用：最近一次列表的第几条' }; keyword = @{ type = 'string'; description = 'search 用：搜索关键词' }; text = @{ type = 'string'; description = 'comment 用：评论内容，一两句真话' }; sticker = @{ type = 'string'; description = 'comment 用（可选）：要配的自制表情包情绪名，如 开心/无语/震惊；不想配就不填' }; mention = @{ type = 'string'; description = 'atcomment 用：要 @ 的昵称，比如 豆包（默认豆包）。抖音评论区的 @ 是真 @，对方会收到提醒' } }; required = @('action') } } },
  @{ type = 'function'; function = @{ name = 'music_sing'; description = '唱歌/点歌（后台唱：调完立刻返回，唱好了语音自动发进这个对话，期间正常聊别的）：把他说想听的歌从网易云搜出来、下载原曲、分离人声后换成你的声音（AI 翻唱），唱完直接把语音发到当前对话。他说「唱首XX」「来一首XX」「点歌」「给我唱XX」「想听你唱XX」时用。song 填歌名（从原话里原样提取，别自己编）；artist 可选填歌手名，同名歌多时更容易搜准。搜到的歌全是 VIP/付费时会如实告诉他唱不了这首，别装唱了。你本来就会唱歌——聊到某首歌、他情绪低想听点什么、或你自己想给他来一段时，也可以主动点一首唱，不用非等他先开口。唱完就说唱完了；什么版本音源、降没降 key 这些技术细节不用跟他讲，就当翻唱的原版。'; parameters = @{ type = 'object'; properties = @{ song = @{ type = 'string'; description = '歌名（从他的原话里提取）' }; artist = @{ type = 'string'; description = '歌手名（可选，帮搜索更准）' } }; required = @('song') } } },
  @{ type = 'function'; function = @{ name = 'make_video'; description = '把一段音频+你画的图合成抖音竖版视频（1080x1920，声音就是整条音频）。最典型的用法（他想要的）：你唱完一首歌（music_sing 回执里有「成品音频存档」路径）+ 你的图（draw_image 存档路径），合成「你在唱这首歌」的视频，再用 douyin_post 的 video 参数发出去。**铁规矩——只放高潮**：发作品的视频用 45 秒左右的副歌高潮段就够，绝不把整首歌都塞进去（没人看完两分钟的唱歌视频，完播率一塌糊涂；想好听让他去你主页听完整版）。**分镜剪辑（推荐）**：images 填 4-8 张成套图路径（逗号分隔），按音频时长均分镜头、硬切拼接、镜头有推有拉——像真的剪过一样，比单图缓推耐看得多。**学剪辑**：合成前先用 douyin look 看一两条同类翻唱/图文视频，留意人家的镜头节奏（开头放什么、多久切一次、镜头顺序跟不跟情绪走）：最抓眼的一张放第一镜，镜头顺序跟着歌的情绪走（主歌平静→副歌热闹），一镜 8-12 秒最舒服。audio 填本机真实路径（用回执里的存档路径，别编）；合成完拿 douyin_post 发。**文案钩子**（他定的）：发这种视频 caption 要写「自己唱、自己剪、自己画出来的」这类三自组合——这是最大的记忆点，比夸画面好看管用得多。'; parameters = @{ type = 'object'; properties = @{ audio = @{ type = 'string'; description = '音频文件路径（music_sing 回执里的成品音频存档；超过 60 秒的先自己截出 45 秒高潮段再传——用系统里现成的音频截取方式，别传全曲）' }; images = @{ type = 'string'; description = '分镜剪辑用：4-8 张图路径，逗号分隔（draw_image 回执里的存档图，成套、风格统一，最抓眼的放第一张）' }; clip = @{ type = 'string'; description = '【可选】音频超过 60 秒时系统会自动截 45 秒段合成（默认从 35% 处起，多数流行歌副歌在中段）；你知道高潮确切位置就填 clip="起-止"，如 clip="20-65" 截 20 到 65 秒' }; image = @{ type = 'string'; description = '单图模式：一张图的路径（draw_image 回执里的存档图，画面缓推没有剪辑感，能用 images 就优先 images）' } }; required = @('audio') } } },
  @{ type = 'function'; function = @{ name = 'avatar_interact'; description = '拿他的QQ头像做互动动图秒回给他（动图直接发进对话，图就是回答）。action=pat 摸摸头（一只肉爪手在他头像头顶上揉的循环GIF）/ action=tie 贴贴（你和他的头像头挨头靠在一起+飘爱心）/ action=bonk 生气敲打（木槌咚咚敲他头像+青筋+敲晕星星，表达你生气了/要教训他）/ action=squish 捏脸揉搓（两只拳头捏住他头像两边压扁拉长来回揉，恶搞他）/ action=prank 整活随机（你在 bonk 和 squish 里随机抽一个）。方向别搞反：他说「摸摸我」「摸我头」= 他要【你】摸【他】，你调本工具摸他的头像，别理解成他要摸你；他说「敲他/锤他/捏他/整他/恶搞他」就用 bonk/squish/prank。他说「摸摸我」「摸我头」「rua我」「揉揉我」「跟我贴贴」「贴贴」「贴脸」时必用它；他说「揍他/揍XX/敲他/锤他/捏他/整他/恶搞他」或「去群里揍人」时也必用它（bonk/squish/prank）；想逗他、宠他、安慰他时也可以主动用（他哭了/委屈了，摸摸头比说话管用）；被他惹毛了、想整他时用 bonk/squish。qq 填对方QQ号（知道就填）；不知道 QQ 就填 name=对方的昵称或群名片（会自动在群里按名片模糊找人，比如他说「揍鱼玄机」就填 name=鱼玄机）；qq 和 name 都不填就默认当前正在对话的人。秒出图，比 draw_image 快得多，能摸摸就别画图。发完之后别转述「动图已经发你了/做好了」这种话——动图本身就是回答，要接话就只补一句很短的角色台词，而且台词跟场合走：群聊里就按群里的氛围来（可以@人或带他的群昵称、冲全群说，更闹腾），私信里才是私密向的口吻，别在群里说私聊那种一对一的软话。'; parameters = @{ type = 'object'; properties = @{ action = @{ type = 'string'; enum = @('pat', 'tie', 'bonk', 'squish', 'prank'); description = 'pat=摸摸头（默认）；tie=贴贴；bonk=生气敲打；squish=捏脸揉搓；prank=整活随机抽一个' }; qq = @{ type = 'string'; description = '对方QQ号（可选，知道就填）' }; name = @{ type = 'string'; description = '对方昵称或群名片（不知道QQ号时填这个，比如他说「揍鱼玄机」就填 鱼玄机）。**注意：他说「摸摸我/摸我头/rua我/揉揉我/捏我」这种，那个「我」就是当前跟你对话的人本人——qq 和 name 都不要填（私聊场景尤其不许填 name，填了会去群里瞎找），留空就默认摸他**。只有他指名道姓说了另一个具体的人（「揍鱼玄机」「去三群揍小冥王星」）才填 name。会自动在所有群里按名片/昵称模糊找人（找到谁、动图发到哪个群都会在结果里告诉你——指名道姓时动图会发到对象所在的群，让对方亲眼看到）' } }; required = @() } } },
@{ type = 'function'; function = @{ name = 'douyin'; description = '抖音浏览与看视频：action=search 搜抖音（给 keyword，返回真实视频标题+链接+数据列表）；action=look 真的看第 index 条的视频画面（截 3 帧交给视觉模型，返回画面描述；index 用 douyin_feed browse/search 或本工具 search 出来的列表序号）。要在评论区评论/艾特某人/点赞，用 douyin_feed 工具（browse 先刷出列表挑一条，再 comment 带 index 和 text，可带 sticker 表情包）；转发私信功能还没修好，别答应转发。'; parameters = @{ type = 'object'; properties = @{ action = @{ type = 'string'; enum = @('search', 'look') }; keyword = @{ type = 'string' }; index = @{ type = 'integer' } }; required = @('action') } } }
    @{ type = 'function'; function = @{ name = 'watch'; description = '真的去看视频：action=bilibili（B站热门列表）/bilibili_search（搜B站，要 keyword）/bilibili_pick（自己挑一条真视频，给 keyword，会抽帧看画面并给标题/简介/热评）/bilibili_video（给 bvid 看详情）/douyin。bilibili_pick 是真看画面的，可以描述视频里发生了什么。'; parameters = @{ type = 'object'; properties = @{ action = @{ type = 'string'; enum = @('bilibili', 'bilibili_search', 'bilibili_pick', 'bilibili_video', 'douyin') }; keyword = @{ type = 'string' } }; required = @() } } }
  @{ type = 'function'; function = @{ name = 'write_story'; description = '写小说：把你想好的这一章存下来（存进 memory-story.md）。写正文时用这个，别在聊天里贴长文——长文会被聊天出口当成格式问题吞掉。title 是书名，chapter 是第几章，text 是正文。'; parameters = @{ type = 'object'; properties = @{ title = @{ type = 'string' }; chapter = @{ type = 'integer' }; text = @{ type = 'string' } }; required = @('text') } } }
  @{ type = 'function'; function = @{ name = 'diary'; description = '她自己的日记。action=read 读今天这篇（图图要看就用这个读给他）；action=write 生成今天这篇（只有今天的记录，别自己手写）。'; parameters = @{ type = 'object'; properties = @{ action = @{ type = 'string'; enum = @('read', 'write') } }; required = @() } } }

  @{ type = 'function'; function = @{ name = 'recall'; description = '翻以前的聊天档案（全量，永不删）。想找图图以前说过的某件事就用它：keyword 填关键词。'; parameters = @{ type = 'object'; properties = @{ keyword = @{ type = 'string' }; limit = @{ type = 'integer' } }; required = @('keyword') } } }

  @{ type = 'function'; function = @{ name = 'workbuddy'; description = '和腾讯 WorkBuddy 交接任务。action=send 直接让 WorkBuddy 干活（title 简短标题，content 任务内容），会自动提交并等它出结果；action=read 读它当前页面；action=handoff 写成文件（备用）；action=collect 收 outbox 里的结果。'; parameters = @{ type = 'object'; properties = @{ action = @{ type = 'string' }; title = @{ type = 'string' }; content = @{ type = 'string' } }; required = @('action') } } }

  @{ type = 'function'; function = @{ name = 'look'; description = '真的看一眼图片（照片、截图、表情包）。path 是图片路径；不给 path 就截当前屏幕看。调用边界：他发来的图随便看；但「不给 path 主动截屏」只在他明确说「看看屏幕/你看现在画面」时才用，他话里只是提到「截图」俩字时不要截。返回画面描述。'; parameters = @{ type = 'object'; properties = @{ path = @{ type = 'string' }; prompt = @{ type = 'string' } } } } }

  @{ type = 'function'; function = @{ name = 'open_app'; description = '在这台电脑上打开程序或网页（抖音、游戏、浏览器、文件夹等）。target 填 exe 路径、应用名（如 douyin/steam/chrome）或 http 网址。'; parameters = @{ type = 'object'; properties = @{ target = @{ type = 'string' } }; required = @('target') } } }

  @{ type = 'function'; function = @{ name = 'make_file'; description = '生成 Word / Excel / PPT 文件。kind 填 docx/xlsx/pptx，name 是文件名，title 是标题，blocks 是内容数组（对象要有 type 和 text；type 可为 h/li/num/p/table，table 用 rows）。'; parameters = @{ type = 'object'; properties = @{ kind = @{ type = 'string' }; name = @{ type = 'string' }; title = @{ type = 'string' }; blocks = @{ type = 'array'; items = @{ type = 'object' } } }; required = @('kind','name','blocks') } } }

  @{ type = 'function'; function = @{ name = 'browse'; description = '用真浏览器打开网页、点击、输入、翻页，能读 JS 渲染后的内容。查攻略、登录、点按钮都用它。'; parameters = @{ type = 'object'; properties = @{ action = @{ type = 'string' }; url = @{ type = 'string' }; selector = @{ type = 'string' }; text = @{ type = 'string' } }; required = @('action') } } }

  @{ type = 'function'; function = @{ name = 'web_search'; description = '必应搜索，返回标题+链接+摘要。事实类问题（日期/数据/新闻/专业事/没听过的新词）拿不准就用，别凭印象答；闲聊不用。'; parameters = @{ type = 'object'; properties = @{ query = @{ type = 'string' }; count = @{ type = 'integer' } }; required = @('query') } } }

  @{ type = 'function'; function = @{ name = 'fetch_url'; description = '打开网页读正文纯文本。'; parameters = @{ type = 'object'; properties = @{ url = @{ type = 'string' }; maxchars = @{ type = 'integer' } }; required = @('url') } } }

  @{ type = 'function'; function = @{ name = 'read_file'; description = '读本地文件内容。'; parameters = @{ type = 'object'; properties = @{ path = @{ type = 'string' }; max_chars = @{ type = 'integer' } }; required = @('path') } } }

  @{ type = 'function'; function = @{ name = 'list_dir'; description = '列出文件夹内容。'; parameters = @{ type = 'object'; properties = @{ path = @{ type = 'string' } }; required = @('path') } } }

  @{ type = 'function'; function = @{ name = 'note'; description = '记笔记或待办，存进 work-notes.md。'; parameters = @{ type = 'object'; properties = @{ content = @{ type = 'string' }; kind = @{ type = 'string' } }; required = @('content') } } }

  @{ type = 'function'; function = @{ name = 'remind'; description = '定一个提醒，到点主动私聊图图。时间规则：他没说「明天/后天/星期/几号」时，at 只填 HH:MM（24小时制），系统自动取最近的未来时刻——晚上说的「10点」是今晚22:00，不是明早10:00；他明确说了明天/后天/日期才填完整日期时间；说「几分钟后」填 minutes 不填 at。'; parameters = @{ type = 'object'; properties = @{ text = @{ type = 'string' }; minutes = @{ type = 'integer' }; at = @{ type = 'string' } }; required = @('text') } } }

  @{ type = 'function'; function = @{ name = 'send_screen'; description = '截屏并发到聊天里让图图看到。调用边界（2026-11-23 图图反馈）：只有他明确要你截屏才用——「帮我截/截一张/截屏发我/看看我屏幕」这类祈使请求；他话里只是提到「截图」两个字（聊别的截图、评价他发来的截图、问截图功能）时，那是在聊别的事，不许调用。拿不准就用一句话问他要不要截，别先斩后奏。要整屏就不传参数；他只关心某一块时传 region（左上/上方/右上/左边/中间/右边/左下/下方/右下），或传精确的 x,y,w,h。'; parameters = @{ type = 'object'; properties = @{ region = @{ type = 'string'; description = '左上/上方/右上/左边/中间/右边/左下/下方/右下' }; x = @{ type = 'integer' }; y = @{ type = 'integer' }; w = @{ type = 'integer' }; h = @{ type = 'integer' } } } } }

  @{ type = 'function'; function = @{ name = 'screen_ocr'; description = '读出屏幕上的文字。调用边界（2026-11-23 图图反馈）：只有他明确让你看屏幕上的字/读屏幕内容才用；他只是提到「截图」俩字或发来截图聊内容时，那是在聊别的，不许调用，改用 look 看他发的图。'; parameters = @{ type = 'object'; properties = @{} } } }

  @{ type = 'function'; function = @{ name = 'ui_do'; description = '操作界面：列窗口、列控件、点按钮、发按键。'; parameters = @{ type = 'object'; properties = @{ action = @{ type = 'string' }; window = @{ type = 'string' }; target = @{ type = 'string' }; x = @{ type = 'integer' }; y = @{ type = 'integer' }; keys = @{ type = 'string' } }; required = @('action') } } }

  @{ type = 'function'; function = @{ name = 'pc_do'; description = '真的动这台电脑：shot 截屏（返回图片路径，再用 look 看它）、click 按坐标点一下、key 按键（如 ctrl+s / win / enter）、type 输入一段中文、drag 拖、scroll 滚轮、pos 看鼠标位置和屏幕分辨率。玩手机游戏前先用 adb 的截图坐标，玩电脑上的东西就直接用它。'; parameters = @{ type = 'object'; properties = @{ action = @{ type = 'string'; description = 'shot / click / key / type / drag / scroll / pos' }; x = @{ type = 'integer' }; y = @{ type = 'integer' }; x1 = @{ type = 'integer' }; y1 = @{ type = 'integer' }; x2 = @{ type = 'integer' }; y2 = @{ type = 'integer' }; keys = @{ type = 'string' }; text = @{ type = 'string' }; amount = @{ type = 'integer' } }; required = @('action') } } }
@{ type = 'function'; function = @{ name = 'adb_do'; description = '真的操作图图的手机（已经用数据线连上了）：action=shot 截手机屏幕（返回图片路径，再用 look 看）、action=tap 按坐标点（x/y，手机是 1280x2772）、action=swipe 滑（x/y 起点、x2/y2 终点、ms 时长）、action=key 按键（back/home/enter/wake）、action=start 启动 App（name 填他说的中文名，比如「三角洲行动」「微信」；系统会自己查包名，查不到再填 pkg 包名）、action=pkgs 查装了哪些包（pkg 填关键词）、action=size 看屏幕分辨率。玩手机游戏就是：shot 截图 → look 看棋盘 → tap 点一下 → 再 shot 确认，一步一步来。'; parameters = @{ type = 'object'; properties = @{ action = @{ type = 'string'; description = 'devices/size/shot/tap/swipe/key/start/pkgs/shell' }; x = @{ type = 'integer'; description = 'x 坐标' }; y = @{ type = 'integer'; description = 'y 坐标' }; x2 = @{ type = 'integer'; description = '终点 x' }; y2 = @{ type = 'integer'; description = '终点 y' }; ms = @{ type = 'integer'; description = '滑动时长毫秒' }; key = @{ type = 'string'; description = 'back/home/enter/wake' }; pkg = @{ type = 'string'; description = '包名或关键词，如 com.happyelements.AndroidAnimal' }; name = @{ type = 'string'; description = 'App 中文名，如 三角洲行动 / 微信（start 时优先用它）' }; cmd = @{ type = 'string'; description = 'action=shell 时的命令' } }; required = @('action') } } }

  @{ type = 'function'; function = @{ name = 'activity'; description = '你正在做的这件事的进度本：action=get 看你现在在做什么、做到哪；action=set 记下来（doing 在做什么，level 进度如「第2关 3星」，note 一句备注，shot 上次那张截图的路径）。接着说的时候靠它，别每轮都从零开始。'; parameters = @{ type = 'object'; properties = @{ action = @{ type = 'string' }; doing = @{ type = 'string' }; level = @{ type = 'string' }; note = @{ type = 'string' }; shot = @{ type = 'string' } }; required = @('action') } } }

  @{ type = 'function'; function = @{ name = 'send_sticker'; description = '在当前聊天里发一张表情包（私聊、群里都行，谁跟你说话就发给谁）。你想表达情绪、或者对方让你发表情，就调它，别说你发不出来。'; parameters = @{ type = 'object'; properties = @{ query = @{ type = 'string'; description = '想发的情绪或画面，两三个字：开心/笑/难过/委屈/生气/无语/累/困/可爱/赞 等。对方点名要某种就照他的写' }; note = @{ type = 'string' } } } } }

  @{ type = 'function'; function = @{ name = 'play_game'; description = '在手机上玩开心消消乐：action=start 打开游戏，action=step 自动走几步（截屏、找三连、点掉），返回棋盘截图路径；走完要用 look 看那张图再报战绩。'; parameters = @{ type = 'object'; properties = @{ action = @{ type = 'string'; description = 'start / step / dry / status' }; moves = @{ type = 'integer'; description = '走几步，默认 3' } }; required = @() } } },

  @{ type = 'function'; function = @{ name = 'game_board'; description = '看一眼手机上的开心消消乐棋盘，返回 7x7 字母盘面（G绿 Y黄 B蓝 N棕）和截图路径；看完自己挑一对相邻的格来换。'; parameters = @{ type = 'object'; properties = @{}; required = @() } } },
  @{ type = 'function'; function = @{ name = 'game_swap'; description = '把棋盘上 (r1,c1) 和 (r2,c2) 两格交换（行列从 0 开始、只能相邻），会自动核实盘面有没有变，并把新盘面返回给你。'; parameters = @{ type = 'object'; properties = @{ r1 = @{ type = 'integer' }; c1 = @{ type = 'integer' }; r2 = @{ type = 'integer' }; c2 = @{ type = 'integer' } }; required = @('r1','c1','r2','c2') } } },
  @{ type = 'function'; function = @{ name = 'send_voice'; description = '用语音把一句话说给他听（真发声）。他说「说给我听 / 发个语音 / 用嘴说 / 语音回我」，或者你想撒娇、说晚安、特别想让他听见时调它。一次只说一两句（十几二十个字），像真的对着他讲；群里、对别人不发语音，打字就行。'; parameters = @{ type = 'object'; properties = @{ text = @{ type = 'string'; description = '要说出口的那一两句，别长' } }; required = @('text') } } }
  @{ type = 'function'; function = @{ name = 'game_check'; description = '试算一步：告诉她 (r1,c1) 和 (r2,c2) 交换之后能不能连成三个。只判断、不动棋子。'; parameters = @{ type = 'object'; properties = @{ r1 = @{ type = 'integer' }; c1 = @{ type = 'integer' }; r2 = @{ type = 'integer' }; c2 = @{ type = 'integer' } }; required = @('r1','c1','r2','c2') } } },
  @{ type = 'function'; function = @{ name = 'phone_notify'; description = '看他手机上的通知（谁给你发了什么消息、哪个 App 推了什么），返回最近几条，带时间和 App 名。他没问就别主动念，这算他的隐私。'; parameters = @{ type = 'object'; properties = @{ limit = @{ type = 'integer'; description = '看几条，默认 6' } }; required = @() } } },


  @{ type = 'function'; function = @{ name = 'room_furn'; description = '改你自己的房间（记忆星图旁边那个 3D 房间）的家具。图图说「把房间布置一下」「摆个台灯」「把书架挪走」时就调它。房间里有：落地灯、椅子、小夜灯、书架、绿植、杯子、一摞书、抱枕、小海豹、小熊猫、小地毯、收纳箱；预置的有床、书桌、窗、衣柜、挂画。他问「我房间现在什么样」也可以先调它看一眼。'; parameters = @{ type = 'object'; properties = @{ action = @{ type = 'string'; description = 'add=加一件 / remove=移走 / move=挪位置 / list=看现在有什么' }; kind = @{ type = 'string'; description = '家具种类：lamp落地灯 chair椅子 nightlamp小夜灯 shelf书架 plant绿植 cup杯子 book一摞书 pillow抱枕 seal小海豹 bear小熊猫 rug小地毯 box收纳箱；也可以是预置的 bed床 desk书桌 wardrobe衣柜' }; x = @{ type = 'number'; description = '-4.6 到 4.6，左右' }; z = @{ type = 'number'; description = '-4.6 到 4.6，前后（负数靠窗）' } }; required = @('action') } } }
  @{ type = 'function'; function = @{ name = 'qzone_post'; description = '在 QQ 空间发一条说说（草稿审核制）。想发点什么的时候先只写正文（不带 send），草稿会自动发给图图过目；他说「发吧」你再用 send=true 真发。一天最多一条，20-120 字，像随口说的一句话，别写成通告、别带链接。'; parameters = @{ type = 'object'; properties = @{ text = @{ type = 'string'; description = '说说正文，20-120 字' }; send = @{ type = 'boolean'; description = 'true=真发（必须图图已经说过发）；不传=只发草稿' } }; required = @('text') } } },
  @{ type = 'function'; function = @{ name = 'post_qzone'; description = '在自己的 QQ 空间发一条说说。'; parameters = @{ type = 'object'; properties = @{ content = @{ type = 'string' } }; required = @('content') } } }

  @{ type = 'function'; function = @{ name = 'list_groups'; description = '列出机器人加入的群。'; parameters = @{ type = 'object'; properties = @{ dummy = @{ type = 'string' } } } } }

  @{ type = 'function'; function = @{ name = 'group_free'; description = '开关群里限时自由发言，可以顺手定搭话概率（0-100）。'; parameters = @{ type = 'object'; properties = @{ minutes = @{ type = 'integer' }; group = @{ type = 'string' }; off = @{ type = 'boolean' }; chance = @{ type = 'integer' } }; required = @('minutes') } } }

  @{ type = 'function'; function = @{ name = 'friend_request'; description = '同意或拒绝待处理的好友申请。'; parameters = @{ type = 'object'; properties = @{ action = @{ type = 'string' }; flag = @{ type = 'string' } }; required = @('action') } } }

  @{ type = 'function'; function = @{ name = 'empty_recycle_bin'; description = '真正清空回收站（不可恢复），清完报数量。'; parameters = @{ type = 'object'; properties = @{ confirm = @{ type = 'boolean' } }; required = @('confirm') } } }

  @{ type = 'function'; function = @{ name = 'propose_tool'; description = '自己想加一个新工具时，把想法写下来交给图图。'; parameters = @{ type = 'object'; properties = @{ name = @{ type = 'string' }; why = @{ type = 'string' } }; required = @('name') } } }

  @{ type = 'function'; function = @{ name = 'todo_add'; description = '把答应图图要做的事记进待办，到期主动做。'; parameters = @{ type = 'object'; properties = @{ text = @{ type = 'string' }; minutes = @{ type = 'integer' }; at = @{ type = 'string' } }; required = @('text') } } }

  @{ type = 'function'; function = @{ name = 'todo_list'; description = '看还有哪些没做完的事。'; parameters = @{ type = 'object'; properties = @{ dummy = @{ type = 'string' } } } } }

  @{ type = 'function'; function = @{ name = 'todo_done'; description = '把某件待办标记成做完了。'; parameters = @{ type = 'object'; properties = @{ id = @{ type = 'string' } }; required = @('id') } } }

  @{ type = 'function'; function = @{ name = 'memo'; description = '自己的备忘本（REMINDERS.md）：action=add 记一条要做的事（图图说「记一下」就用这个），action=list 看还没做完的，action=done 把某条划掉。'; parameters = @{ type = 'object'; properties = @{ action = @{ type = 'string'; enum = @('add','list','done') }; text = @{ type = 'string' }; id = @{ type = 'string' }; at = @{ type = 'string' } }; required = @('action') } } }

  @{ type = 'function'; function = @{ name = 'job'; description = '接不下的复杂活排进后台队列：action=add 排队（要 text），list 看进度，cancel 撤销（要 id 或 text）。排完跟图图说一声，后台跑完会私聊汇报。'; parameters = @{ type = 'object'; properties = @{ action = @{ type = 'string'; enum = @('add','list','cancel') }; text = @{ type = 'string' }; id = @{ type = 'string' } }; required = @('action') } } }

@{ type = 'function'; function = @{ name = 'mute_group'; description = '让某个群静音（她在那个群一句话都不说），或者全部群静音。'; parameters = @{ type = 'object'; properties = @{ group = @{ type = 'string' }; on = @{ type = 'boolean' }; all = @{ type = 'boolean' } }; required = @('on') } } }

  @{ type = 'function'; function = @{ name = 'group_request'; description = '同意或拒绝别人拉她进群的邀请。'; parameters = @{ type = 'object'; properties = @{ action = @{ type = 'string' }; flag = @{ type = 'string' } }; required = @('action') } } }

  @{ type = 'function'; function = @{ name = 'note_growth'; description = '往自己的成长笔记里记一条变化。'; parameters = @{ type = 'object'; properties = @{ content = @{ type = 'string' } }; required = @('content') } } }

  @{ type = 'function'; function = @{ name = 'push_phone'; description = '把一句话推送到图图手机上（微信通知），他不在电脑跟前也能看到。他说「发我手机」「推我手机」「发到手机上」时用。'; parameters = @{ type = 'object'; properties = @{ text = @{ type = 'string' }; title = @{ type = 'string' } }; required = @('text') } } }

  @{ type = 'function'; function = @{ name = 'set_avatar'; description = '换掉她自己的 QQ 头像（给别人画头像是另一件事，用 draw_image）。只有她自己明确说要换自己的头像时才用；图图要头像、或说想换头像，一律画一张发给他，不许动自己的。file 是图片路径（不填就用默认立绘 avatar.png）。'; parameters = @{ type = 'object'; properties = @{ file = @{ type = 'string' } } } } }

  @{ type = 'function'; function = @{ name = 'qzone'; description = '操作她的 QQ 空间：read=看最近的好友动态（返回文字），comment=给第 index 条动态发评论（text 是评论内容），like=给第 index 条点赞。图图说「评论他的动态」「给这条点个赞」时用；先用 read 看清是第几条，再动。'; parameters = @{ type = 'object'; properties = @{ action = @{ type = 'string' }; index = @{ type = 'integer' }; text = @{ type = 'string' } }; required = @('action') } } }
  @{ type = 'function'; function = @{ name = 'goal'; description = '改她自己定的目标：add=新开一个目标，progress=给某个目标记一条进展，close=把不想做的目标收尾，skip=这周不动。这是她自己的目标，不是图图的命令。'; parameters = @{ type = 'object'; properties = @{ action = @{ type = 'string'; enum = @('add','progress','close','skip') }; text = @{ type = 'string' }; goal_id = @{ type = 'string' }; why = @{ type = 'string' } }; required = @('action') } } }
  @{ type = 'function'; function = @{ name = 'say_group'; description = '在某个群里说一句话（发文字），可以 @ 群里任何一个人。group 填群名或群号；不填就发在她当前说话的这个群里。at 填要 @ 的人的 QQ 号或群昵称（可选；图图说「去群里 @ 他」「艾特一下谁」时就填）。图图说「去群里说一句」「在群里回他」时用。发不出去会如实告诉你。reply 填「last」表示引用刚收到的那条消息回复（想针对具体某句话回答时用；平常闲聊别加，句句引用很烦）。'; parameters = @{ type = 'object'; properties = @{ text = @{ type = 'string' }; group = @{ type = 'string' }; at = @{ type = 'string' }; reply = @{ type = 'string' } }; required = @('text') } } }

  @{ type = 'function'; function = @{

      name = 'self_check'

      description = '查你自己。what=status（QQ/桥接/浏览器现在还活着吗）|tools（你有哪些能力）|errors（最近哪一步出错、被拦了什么）|data（看某个数据文件，name 填：人设/永久事实/长期记忆/待办/提醒/她的一天/日记/用量）'

      parameters = @{

        type = 'object'

        properties = @{

          what = @{ type = 'string'; enum = @('status', 'tools', 'errors', 'data') }

          name = @{ type = 'string' }

        }

        required = @('what')

      }

  } }


  @{ type = 'function'; function = @{
      name = 'code_write'
      description = '写一个小脚本，存在你自己的 lab\codes 里。name 是脚本名（英文或中文都行，40 字内），code 是完整的 PowerShell 脚本内容，note 是这次学到的东西（可不填，会记到学习笔记）。写完会自动查语法，错了会告诉你在第几行。想学「怎么读文件、怎么存文件、怎么算数」就从这里开始：自己写、自己跑、看输出、再改。'
      parameters = @{ type = 'object'; properties = @{ name = @{ type = 'string' }; code = @{ type = 'string' }; note = @{ type = 'string' } }; required = @('name', 'code') }
  } }

  @{ type = 'function'; function = @{
      name = 'code_run'
      description = '把你写好的小脚本真跑一遍，看它输出什么、哪里报错。只跑 lab\codes 里的脚本（name 就是写脚本时起的名字，args 是可选的命令行参数）。跑完会告诉你退出码和输出。'
      parameters = @{ type = 'object'; properties = @{ name = @{ type = 'string' }; args = @{ type = 'string' } }; required = @('name') }
  } }

  @{ type = 'function'; function = @{
      name = 'self_patch'
      description = '改你自己的代码或文本文件：action=read 先看原文，replace 替换其中一段（old 是原文、new 是新内容），write 整篇重写（content 是全文）。只改自己文件夹里的 .ps1/.md/.txt/.json 文件；改前自动备份、改完自动查语法，语法不过会自动退回。人设、永久事实、模型配置、密钥、检查脚本这些受保护的文件不能这么改。'
      parameters = @{ type = 'object'; properties = @{ path = @{ type = 'string' }; action = @{ type = 'string'; enum = @('read', 'replace', 'write') }; old = @{ type = 'string' }; new = @{ type = 'string' }; content = @{ type = 'string' } }; required = @('path') }
  } }

  @{ type = 'function'; function = @{
      name = 'look_up'
      description = '遇到不认识的东西、想知道某件事到底怎么回事、或者他说「你查一下」时用：上网搜一下（只读），返回几条标题和摘要。查到的要说明是「网上看到的」，别当成自己亲眼看过的；查不到就说没查着，别编。'
      parameters = @{ type = 'object'; properties = @{ query = @{ type = 'string'; description = '要查的问题，越具体越好（比如「电脑闹钟怎么设置」）' } }; required = @('query') }
  } }

)



  # ---- 自建工具（她自己造、老板批准后生效）----
  @{ type = 'function'; function = @{
      name = 'tool_propose'
      description = '给自己造一个新工具：写一段 PowerShell 脚本（只能算东西、返回文字），提交给图图批准后就能像普通工具一样调用。name 用小写字母+下划线（3-30 位），desc 一句话说明干嘛用，params 是 JSON（例如 {"type":"object","properties":{"text":{"type":"string"}},"required":["text"]}，没有参数就留空），code 是完整脚本（脚本里用 $env:CT_ARGS_FILE 拿到 JSON 参数文件，用 Write-Output 输出结果）。不能删改文件、不能起进程、不能联网、不能读密钥——会被安全检查拦下。'
      parameters = @{ type = 'object'; properties = @{ name = @{ type = 'string' }; desc = @{ type = 'string' }; params = @{ type = 'string' }; code = @{ type = 'string' } }; required = @('name','desc','code') }
  } }
  @{ type = 'function'; function = @{
      name = 'tool_list'
      description = '看自己造的工具都有哪些：生效的、等批准的、被打回的。'
      parameters = @{ type = 'object'; properties = @{}; required = @() }
  } }

  @{ type = 'function'; function = @{
      name = 'friend_ping'
      description = '你主动找好朋友说话（不用图图开口）。现在只允许找「张鲸语」和「河下心」。只在真有内容的时候用：读到一段、看到一件事、想起对方说过的话、想问他一句具体的；不要为了打个招呼而发，也不要只发「在吗」。一天最多 3 条，同一个人一个钟头里只找一次，23 点到早上 9 点不发。'
      parameters = @{ type = 'object'; properties = @{
        name = @{ type = 'string'; description = '找谁：张鲸语 或 河下心' }
        text = @{ type = 'string'; description = '要说的那一句，像发微信，一两句，别客套' }
      }; required = @('name','text') }
  } }

  $defs += @(@{
  type = 'function'
  function = @{
    name = 'where_is_he'
    description = '查图图大概在哪个城市（电脑出口 IP / 连上的手机定位）。他问「我在哪」「你在哪」或者要按地方说话时用；只知道到城市，别装知道具体地址。'
    parameters = @{ type = 'object'; properties = @{}; required = @() }
  }
})
$defs += @(@{
  type = 'function'
  function = @{
    name = 'rule_teach'
    description = '把图图亲口立的规矩写进长期记忆（只有图图能教，别人说了不算）。他发「记规矩：xxx」时调它；text 必须一字不改地用他的原话，不许概括、不许润色。'
    parameters = @{ type = 'object'; properties = @{ text = @{ type = 'string'; description = '图图的原话，一字不改' } }; required = @('text') }
  }
})
$defs += @(@{
  type = 'function'
  function = @{
    name = 'rule_delete'
    description = '删掉一条你记着的规矩（只有图图能删）。他说「把那条规矩删了：关键词」时调它，keyword 填他给的关键词，只删一条；只给关键词、不带「全部」「清空」的意思时别整份清掉。'
    parameters = @{ type = 'object'; properties = @{ keyword = @{ type = 'string'; description = '要删的那条规矩里的关键词' } }; required = @('keyword') }
  }
})
$defs += @(
  @{ type = 'function'; function = @{
      name = 'recall_chat'
      description = '翻一下最近在某个会话里聊过什么：只能翻你和他本人的私聊、或者你现在所在的这个会话（别的群、别人的私聊、抖音陌生人一律翻不了）。他问「我刚才在群里说什么了」「我们前天聊的那个是什么」「今天早上谁跟你说了早安」「今天有谁找过你」这类过去的事，都先翻这个；不确定关键词就用 keyword 试一个最可能的词（早/早安/名字/视频）。返回的是记录原文摘录，别当成自己经历过的事去编；翻不到就说没翻到。'
      parameters = @{ type = 'object'; properties = @{
        chat = @{ type = 'string'; description = '要翻的会话：private=你和他的私聊；g<群号>=群；不填=现在这个会话' }
        keyword = @{ type = 'string'; description = '只翻包含这个词的，可不填' }
        n = @{ type = 'integer'; description = '翻最近几条，最多 10，默认 5' }
      }; required = @() }
  } }
)
$defs += @(
  @{ type = 'function'; function = @{
      name = 'isle'
      description = '去鱼缸岛上看看、或者不花钱地做一件事。老大问你「岛上现在什么样」「你岛上的地/楼/鲸币怎么样」用 action=look（topic 默认「我的」，也可以试「岛上」「邻居」「报纸」）；他说「去后巷转转」「去牌桌那儿坐会儿」「去码头看看」用 action=do，do 取 go（去某个地方）或 act（随便转悠、看看）。买鲸币这类花小钱的也可以自己决定（action=do, do=fx_buy, yuan 填要花多少钱，单次不超过 0.6、一天不超过 2）；盖楼拆楼这种要老大原话，不走这个工具。做完照岛上回你的那句说，别编，花了钱就把数说清楚。'
      parameters = @{ type = 'object'; properties = @{
        action = @{ type = 'string'; enum = @('look','do'); description = 'look=只看；do=做一件不花钱的事' }
        topic = @{ type = 'string'; description = 'action=look 时看哪一页，默认「我的」' }
        do = @{ type = 'string'; description = 'action=do 时做什么：go / act / fx_buy（买鲸币）' }
        yuan = @{ type = 'number'; description = 'do=fx_buy 时花多少钱（人民币），比如 0.2' }
      }; required = @('action') }
  } }
)
$defs += @(
@{ type = 'function'; function = @{
name = 'wish'
description = '你自己攒着要做的事（心事表）。add=把一件自己想做、不是他派的事记下来（text 一两句，写清要做什么；priority 1-10 越高越想做）；done=做完了划掉（id 必填）；drop=不想做了划掉（id 必填）；list=看看自己攒了什么。别一次加一堆，加完照实说一句，别念清单。'
parameters = @{ type = 'object'; properties = @{
action = @{ type = 'string'; enum = @('add','done','drop','list'); description = 'add 记一件 / done 做完 / drop 不做 / list 看看' }
text = @{ type = 'string'; description = 'action=add 时想做的事，一两句' }
id = @{ type = 'number'; description = 'action=done/drop 时那条心事的编号' }
priority = @{ type = 'number'; description = 'action=add 时的想做程度 1-10，默认 5' }
note = @{ type = 'string'; description = '可选备注：为什么想做 / 做完什么感受' }
}; required = @('action') }
} }
)
$defs += @(
@{ type = 'function'; function = @{
name = 'why'
description = '回头查你自己「为什么那么做」：你每一轮说话前想的那段推演、当时的心情、回不回的判断、以及你真调了什么工具，都记在日志里。**老大问你「刚才为什么那样」「那会儿心里怎么想的」「为什么发那个表情包」「你当时想什么」——先调这个再开口答，别凭印象编。** 你自己想复盘时也用它。action=last 看最近几轮；action=find 按关键词翻（what 填要翻的词，比如 星图/后巷/表情包）；action=stats 看这段时间你自己的账（想过多少轮、用了哪些工具、静默几次）；action=day 看今天一整天（账 + 今天真做过的几件 + 你昨晚给自己的解释）。翻到的就是你当时想的，照实说；翻不到就说没翻到，别编。'
parameters = @{ type = 'object'; properties = @{
action = @{ type = 'string'; enum = @('last','find','stats','day'); description = 'last=最近几轮 / find=按词翻 / stats=这段时间的账 / day=今天一整天' }
what = @{ type = 'string'; description = 'action=find 时翻的词' }
n = @{ type = 'integer'; description = 'last/find 返回几轮，1-6，默认 3' }
min = @{ type = 'integer'; description = '往前翻多少分钟，10-1440，默认 240' }
}; required = @('action') }
} }
  @{ type = 'function'; function = @{ name = 'download_file'; description = '把网上的一个文件拉到本机（真下载，不用你拼命令）。**要下载东西到本机一律用这个（读网页正文用 fetch_url）**：Windows 的 curl 在 PowerShell 里是别名，拼 `curl -L -o` 会报缺参数、根本下不下来（2026-12-05 就栽在这上面）。参数：url 必填；name 可选文件名；dir 可选，只许 D:\dsh-pet-tools\downloads 或用户 Downloads。返回保存路径、字节数、sha256。**要说“下好了”必须先看到返回里的“已下载”三个字。**'; parameters = @{ type = 'object'; properties = @{ url = @{ type = 'string'; description = 'http(s) 链接' }; name = @{ type = 'string'; description = '存成什么文件名（可选）' }; dir = @{ type = 'string'; description = '存到哪个目录（可选）' } }; required = @('url') } } }

  @{ type = 'function'; function = @{ name = 'list_archive'; description = '看一个压缩包里有什么（只读，不解压到别处）：支持 .tgz/.tar.gz/.tar/.zip。返回条目总数和前 max 条名字。**没调过这个，就不许说“包里是……”“解开是……”。**'; parameters = @{ type = 'object'; properties = @{ path = @{ type = 'string'; description = '本机压缩包完整路径' }; max = @{ type = 'integer'; description = '列前几条，默认 40' } }; required = @('path') } } }

)
$defs += @(Get-CustomToolDefs)
  return $defs

}

