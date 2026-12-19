# Not Boring Notch Local 个人构建

个人版使用 macOS 26 或更高版本。以下命令在仓库根目录执行，验证环境为 Xcode 27.2。个人版安装在 `~/Applications/Not Boring Notch Local.app`，Bundle ID 为 `com.allenreder.notboringnotch.local`。公开版可以保留。切换版本前先退出另一个版本，以免争用刘海和全局快捷键。

## 安装和回滚

```bash
./scripts/install-local.sh
./scripts/install-local.sh --status
open "$HOME/Applications/Not Boring Notch Local.app"
```

安装脚本从当前分支的 `HEAD` 导出源码，在临时目录准备依赖、构建 Release，保留沙盒权限并重新进行 ad-hoc 签名。未提交的改动留在工作区。安装包通过签名、Bundle ID、沙盒及必要权限、内嵌 XPC 服务标识检查后才会替换个人版。脚本保留一份上个版本，`--status` 显示两份应用的版本和提交。

退出个人版后执行 `./scripts/install-local.sh --rollback` 交换两个版本。回滚仅替换应用文件，保留设置、凭据、聊天缓存和 Gateway 上的会话。

## 连接和使用

打开「设置 → Hermes → 通用」，输入与 Usual Bot 相同的 Gateway 地址，点击「在浏览器中登录」。个人版通过自己的浏览器授权访问该网关上已有的 Bot Chat。退出登录会清除个人版在该网关的本地草稿和聊天缓存，保留本机偏好。

| 操作 | 行为 |
| --- | --- |
| `⌥Return` 或点聊天图标 | 打开选定的默认 Bot，初始设置为上次使用的 Bot。快捷键可在「通用」中更改或清空 |
| `⌘1` 到 `⌘9` | 在聊天页按顶部头像顺序切换到对应 Bot，悬停头像可以查看快捷键 |
| `Tab` / `⇧Tab` | 在消息输入框中切换 Bot，各自保留草稿 |
| `Return` / `⇧Return` | 发送 / 换行。输入法组词时先确认候选 |
| `/btw` 后跟问题 | 临时提问。回答单独显示，可独立滚动和关闭 |
| `Esc` | 收起刘海，保留草稿和正在执行的对话 |
| `⌥Space` 后输入 `@research 整理今天的笔记` | 选中对应 Bot，按回车打开草稿，确认后再发送 |
| 点击回复横幅或收件箱中的 Bot | 打开对应的聊天。多个 Bot 同时运行时，可在收件箱中选择 |

聊天页使用单栏布局，默认展开到 760 × 680 pt。顶部横排的 Bot 头像优先显示网关照片，缺省时按 Bot 标识确定插画。外部网址的媒体需要点按确认后才会加载。

<img src="images/hermes-chat.png" alt="Hermes 离线演示，顶部头像栏下方展示模拟图片和语音对话" width="706">

- **阅读 Markdown**　聊天消息、流式回复和 `/btw` 回答支持标题、行内代码、链接、引用、列表、任务清单和表格。长代码和宽表格可以横向滚动。点代码块右上角的拷贝按钮可复制代码。点 Agent 气泡下方的复制按钮，或右键选「复制 Markdown 原文」，可复制整条回复，保留格式标记、表格、代码围栏和图片链接。单个代码块超过 16 KiB 或语言未识别时，仍完整显示等宽文本，省略语法着色。
- **发送失败**　文字和图文提交后，如果网关拒收，待发箱会保留原文和已上传的附件引用。重试沿用原会话和提交 ID。编辑时先清空输入框，避免把旧附件带进新草稿。在文件上传完成前失败且已有新草稿时，用「恢复草稿」取回上一条的文字和附件。
- **投递状态待确认**　退出或断线前尚未收到回执的消息会在重连时核对历史。如果是运行中追加的指令，或原会话已更换，请先确认对方是否收到。没有安全重试途径时只提供手动编辑或丢弃。重启后，图文待发项只有上传引用，可在原会话重试；仅在原始文件还在内存时可以编辑。
- **图片预览**　单击消息里的图片可放大或收起，双击可在独立窗口预览原图。按 Esc 或空格关闭预览，返回原对话。
- **复制与下载**　将鼠标移到图片上，或右键点击图片，选择「复制图片」或「下载图片」。预览窗口中也有这两个按钮。下载会保留原始格式，保存在系统的下载文件夹，重名时会自动编号。
- **发图片**　点输入框左侧的回形针选择图片，也可以直接粘贴。发送前可以双击缩略图预览，右键复制或下载，也可以点叉号移除。
- **发语音**　点麦克风开始录音，首次使用需允许麦克风访问。点停止后可试听、删除或发送。录音最长五分钟，收起窗口或切换 Bot 会取消正在录制的语音。已选图片和录完的语音按会话暂存在内存中，退出应用后清除。点击发送后，即使收起刘海或切换 Bot，转写和投递仍继续发往原会话。实际连接的会话变化时会中止原上传，保留草稿。若转写失败或没有识别到文字，可以重试或选择仅发送原始语音。
- **听语音**　收起刘海、滚动消息或切换 Bot 时继续播放。重新打开原消息可以暂停或拖动波形调整进度。播放另一条语音会停止上一条，开始录音或试听草稿会暂停消息。锁屏、退出登录或切换网关时停止播放。收到转写时可展开文字。

常规命令可允许一次或拒绝，提问可选择或输入答案。网关确认后才在原位置显示本机决定。其他设备已经处理或请求过期时，刘海会提示本次操作没有生效。网关明确拒绝答复且请求仍有效时，可以在原卡片上重新选择。密码、保险库和额外授权通过 Usual Bot 处理。锁屏时隐藏聊天和提醒，Hermes 提醒不会写入收件箱历史文件。

### 聊天界面

聊天区沿用刘海底色。每条消息在气泡内显示时间。同一天、同一发送者、同一方向且相隔不到 10 分钟的普通消息连续排列，仅在组尾显示尾巴和发消息的 Bot 头像。点击左侧回形针添加图片时，刘海暂时收至顶部栏，把鼠标操作交给系统文件窗口。取消选择或图片读入草稿后，聊天恢复原高度。确认预览后，点发送才会上传图片。右侧麦克风可录制语音。输入文字后，发送键移入输入框，仍可点击旁边的小麦克风录制带说明的语音。

在对话底部发送文字时，输入框中的文字移入对应的消息气泡。动画时序参考 [Telegram macOS](https://github.com/TelegramMessenger/telegram-macos/blob/46a3378ec05122a2adddd6ba32e0419f6c770a26/packages/ChatUI/Sources/ChatUI/ChatTextSendFlight.swift#L9-L14)。手动滚动时、开启「减弱动态效果」或整条消息超出可见区域时跳过飞入动效。

### 本机偏好

点击聊天右上角的齿轮，或打开「设置 → Hermes」。以下偏好只保存在这台 Mac 上，Bot 排序、默认选择、隐藏和静音按网关分别记录。

- **Bot 管理**　拖动行调整顺序，也可以右键上移或下移。置顶的 Bot 排在最前，拖到置顶行上会一并置顶。头像栏、数字快捷键和启动器的 `@` 列表共用这个顺序。隐藏会移除这些入口，仍能收到通知。点通知可临时打开隐藏的 Bot，切走或收起聊天后恢复隐藏。点「已隐藏的 Bot」中的「显示」可永久恢复。启动器和通知指定的 Bot 优先于默认选择。
- **通知**　分别控制运行中的头像、回复与任务完成、审批与提问、回复预览。回复横幅默认停留 4 秒，可以设为 1–60 秒。关闭预览会同时隐藏横幅、等待队列和收件箱里的回复正文。展开「静音的 Bot」可关闭指定 Bot 的活动头像和提醒，聊天继续收取消息。Hermes 提醒独立于「通知 → 刘海通道」开关。
- **外观**　调节窗口宽度（640–960 pt）、高度（500–840 pt）、消息字号（12–20 pt）、消息头像大小（22–42 pt）和发送气泡颜色。预览使用示例消息。聊天窗口会适应当前屏幕，最大占屏幕宽度的 94% 和高度的 80%。
- **外观 → Agent 气泡颜色**　用系统选色器自定义所有 Agent 的气泡颜色，设置页会实时预览并显示色值。文字、表格和语音波形会适应底色。点旁边的「重置」可单独恢复默认蓝灰色。
- **外观 → 处理中动画**　默认蓝色光球。可以改为点阵波纹、粒子球、环绕轨道、跳动三点，或恢复系统转圈和文字。等待回复时播放，网关提供具体状态时会在旁边显示说明，正文开始输出时切换到文字。开启系统的「减弱动态效果」后显示静态图标。

个人版的刘海通道默认监听 `127.0.0.1:46000`。Claude Code 与 Codex 的脚本位于 `~/.not-boring-notch-local/bin`，pi 和 OpenCode 的扩展文件名带有 `-local`。需要时在个人版的通知设置中分别开启。若两个版本同时启用同一个 Agent，Agent 会运行两份独立的 hook。Usual Bot 和启动器默认都使用 `⌥Space`，同时使用时请为其中一个改键。

## 在开发分支试用

首次用 Xcode 打开工程前或更新 HermesKit 补丁后，先运行 `./scripts/prepare-hermeskit.sh`。在 Xcode 的 Run 环境变量里设置 `NOTCH_HERMES_DEMO=1` 可用 Debug 构建体验模拟对话。也可从终端启动。

```bash
./scripts/prepare-hermeskit.sh
xcodebuild -project NotBoringNotch.xcodeproj -scheme NotBoringNotch \
  -configuration Debug -derivedDataPath build/DerivedData build
NOTCH_HERMES_DEMO=1 "build/DerivedData/Build/Products/Debug/Not Boring Notch.app/Contents/MacOS/Not Boring Notch"
```

直接安装已构建的个人版可用 `--from-app`。以下命令将安装和版本查询限定在临时目录，未带提交标记的包显示为 `prebuilt`。

```bash
(
  export NOTCH_INSTALL_DIR="$(mktemp -d)"
  ./scripts/install-local.sh --from-app "build/DerivedData/Build/Products/Debug/Not Boring Notch.app"
  ./scripts/install-local.sh --status
)
```

## 本地验证

- `bash Tests/LocalInstallTests.sh` 在临时目录用小型签名应用验证安装、状态、回滚和异常处理。
- 按上文构建 Debug 后运行 `./scripts/test-hermes-demo.sh` 和 `./scripts/testing/hermes-conversation.sh`。两者均接受自定义的 DerivedData 路径作为第一个参数。后者用内存中的模拟网关和回声回复连接两个独立的 `HermesChatStore`，交替发送中英文消息、收起重开聊天，再用全新客户端核对历史和顺序。还会模拟提交拒收、回执前退出、追加指令无法确认、队列暂停、转写及上传中更换会话、审批被其他客户端处理、改名及旧名称复用、窗口失焦、跨网关的历史和头像延迟返回。登录页、实际网络和真实模型需要单独联调。

## HermesKit 来源与隔离

`scripts/prepare-hermeskit.sh` 从 [Usual Bot 的固定提交](https://github.com/usual-labs/usual-bot/tree/e133e93cc49e04a7eb58d2a756bcbec9e84fb07e/Packages/HermesKit) 导出 `Packages/HermesKit` 及 Apache 2.0 许可证到 `Vendor/HermesKit`。脚本还会从同一提交导出 Usual Bot 的 50 张 Bot 插画和 Hermes 图标，随应用放在 `Resources/HermesAvatars`，附带原项目许可证和来源。该包的 Git 树与 Usual Bot 个人版 `4c0e042` 一致。脚本只修改生成的副本，给钥匙串服务、草稿目录、离线缓存、播放临时文件和 Demo 数据加独立名称。应用通过自己的浏览器授权登录 Hermes Gateway。

已有包含固定提交的 Usual Bot 克隆时，可在上述命令前设置 `export USUAL_BOT_REPO="$HOME/code/usual-bot"`，直接从 Git 对象准备 HermesKit。其他 Swift 包首次解析仍可能需要网络。

`scripts/hermeskit-patches/` 中的补丁按文件名顺序应用，覆盖审批确认与排序、提交持久化及恢复、附件投递、跨网关隔离和会话状态观察。准备脚本会检查脚本与补丁内容的指纹。更新依赖或补丁后重新运行准备脚本，成功后才会替换现有副本。生成目录由脚本管理，本地调整请保存在补丁或准备脚本里。
