# xiaomi-harness

通过 macOS「小米互联服务」窗口，让脚本或 AI Agent 读取并操作真实的小米手机。

项目只使用 macOS 原生能力：`screencapture` 截取手机窗口、Vision OCR 识别文字、CGEvent 点击和拖动、跨设备剪贴板输入中英文。无需 ADB、Python 或第三方运行时依赖。

## 功能

- 自动发现小米互联中的手机窗口
- 截图、中文/英文 OCR、文字查找与等待
- 生成适合视觉模型读取的压缩 JPEG
- 按文字或相对坐标点击、长按、滚动和滑动
- 输入中英文，发送常用按键
- Android 返回、桌面、最近任务快捷导航
- 检测连接中、断连、锁屏和隐私保护页面
- 操作后等待画面稳定并判断是否发生变化
- 内置 Codex Skill，便于 Agent 按安全流程调用

## 环境要求

- macOS
- 已安装并登录「小米互联服务」
- 已在妙享桌面中打开手机窗口
- Xcode Command Line Tools（提供 `swiftc`）
- 给运行命令的终端开启：
  - 系统设置 → 隐私与安全性 → 屏幕与系统音频录制
  - 系统设置 → 隐私与安全性 → 辅助功能

## 快速开始

```bash
chmod +x xiaomi-harness
./xiaomi-harness doctor
./xiaomi-harness state
./xiaomi-harness ocr
```

启动器会在首次运行或源码更新后自动将 `xiaomi-harness.swift` 编译到 `.build/`。

如需全局调用：

```bash
mkdir -p "$HOME/.local/bin"
ln -sf "$(pwd)/xiaomi-harness" "$HOME/.local/bin/xiaomi-harness"
```

## 常用命令

```bash
xiaomi-harness windows
xiaomi-harness state
xiaomi-harness screenshot --output /tmp/xiaomi-screen.png
xiaomi-harness vision-screenshot --output /tmp/xiaomi-vision.jpg
xiaomi-harness ocr
xiaomi-harness find-text "设置"
xiaomi-harness wait-text "设置" --timeout 8
xiaomi-harness tap-text "设置" --wait
xiaomi-harness tap 180 400 --wait
xiaomi-harness long-press 180 400
xiaomi-harness scroll up --wait
xiaomi-harness type "中文和 English 都可以" --wait
xiaomi-harness press return --confirm-risk
xiaomi-harness back
xiaomi-harness home
xiaomi-harness recents
xiaomi-harness open-app Chrome --wait
xiaomi-harness wait-stable
```

运行 `xiaomi-harness help` 查看完整参数。

## 坐标与视觉截图

OCR 和 `tap` 坐标均相对于手机窗口左上角，窗口移动后依然有效。若同时打开多个手机窗口，先运行 `windows`，再添加 `--window-id ID`。

文字目标优先使用 OCR。图标、图片、视频内容或布局关系无法只靠 OCR 判断时，使用 `vision-screenshot` 生成压缩 JPEG。返回结果包含 `tapScaleX` 和 `tapScaleY`；视觉模型在图片中给出的坐标分别乘以这两个值，即为 `tap` 使用的窗口坐标。

## Agent Skill

仓库内置 Skill：`skill/xiaomi-harness`。安装到 Codex：

```bash
mkdir -p "${CODEX_HOME:-$HOME/.codex}/skills"
cp -R skill/xiaomi-harness "${CODEX_HOME:-$HOME/.codex}/skills/"
```

之后可直接让 Agent 检查手机画面、打开应用、点击、滚动或输入文字。

## 工作原理

```text
小米手机
  ↓ 小米互联投屏
macOS 手机窗口
  ├─ screencapture → PNG / JPEG
  ├─ Vision OCR    → 文本与相对坐标
  └─ CGEvent       → 点击、拖动、键盘输入
```

这是窗口级鼠标键盘自动化，不是 Android 系统 API，也没有可靠的语义树。不同小米互联版本、窗口缩放和手机导航方式可能需要重新校准。

## 安全边界

每次操作后应使用 OCR、截图或 `--wait` 验证结果。发送、发布、关注、点赞、评论、删除、支付和交易等对外或难以撤销的操作默认受保护：征得用户明确同意后，再显式添加 `--confirm-risk`。

验证码、权限弹窗、密码、支付信息和隐私保护页面应交还用户处理。
