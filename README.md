# Rising 日新

Rising 是一个用 SwiftUI 和 AppKit 写的 macOS 应用。把桌面日历、日程、账本和日记放在一起，也可以通过桌面语音助手聊天、记录和准备日程。

## 可以用它做什么

- **从桌面看日程**：在周历与月历之间切换，点日期查看安排，双击日期快速新建。支持完成、快捷改期和撤销。
- **对着蓝色悬浮球说话**：实时查看本机转写，可以打字追问。明确要新增日程或记账时，助手会先展示可修改的草稿，由你确认后保存。
- **做计划、记账、写日记**：用智能规划生成待确认日程，从账本查看收支，用日记保存文字和心情。规划页语音输入会追加到需求中，点击「生成日程草稿」才发送规划请求。

![桌面小组件旁的语音助手，使用测试对话](docs/desktop-assistant.png)

## 从源码构建

需要 **macOS 14 或更新版本**，以及提供 Swift 编译器和 macOS SDK 的 Xcode Command Line Tools。此仓库提供源代码，可以在 Mac 上构建自己的应用。

```sh
xcode-select --install
git clone https://github.com/lizhexiang2005-creator/Rising.git
cd Rising
./build.sh
open Rising.app
```

已安装命令行工具时可跳过第一行。构建脚本会编译应用、运行自测并签名。应用生成在仓库目录，可以拖到「应用程序」。自测包含窗口事件和桌面交互，请在已登录的图形桌面运行。也可以运行 `./Rising.app/Contents/MacOS/CalendarLedger --self-test` 单独重跑测试。

本地构建默认采用 ad hoc 签名。macOS 在签名身份变化后可能重新询问录音权限。已有合适的签名身份时，可用 `RISING_SIGN_IDENTITY` 指定构建身份。公开版可使用系统字体，也支持自行从上游安装或打包霞鹜文楷。详见[第三方组件与素材](THIRD_PARTY_NOTICES.md)。

## 全局快捷键

可在「个人信息 → 全局快捷键」改键、禁用或检查冲突。

| 默认按键 | 操作 |
| --- | --- |
| ⌥ 空格 | 呼出小组件 |
| ⌥⇧N | 新建日程 |
| ⌥⇧J | 快速日记 |
| ⌥⇧R | 开始或停止桌面助手录音 |
| ⌥⇧V | 呼出独立的日程指令助手 |
| Esc | 收起当前助手或小组件面板，保留本次运行中的草稿 |

## 模型、权限和数据

日程、收支和日记等数据存放在本机的 `~/Library/Application Support/CalendarLedger/`。本地数据由多个 JSON 文件保存。开发构建与同身份的已有安装共用这些文件，请在调试时使用独立测试数据。单元和交互自测用临时样例。

- **语音**通过 Apple Speech 的本机普通话识别转写，需要 macOS 的麦克风与语音识别权限，以及本机识别的语言支持。应用不保存录音、不把音频发给模型。没有麦克风权限时仍可键入。
- **模型服务**可在「个人信息 → 模型服务」配置兼容 Chat Completions 的服务地址、模型与密钥。密钥存放在当前用户的本地文件中，使用文件权限限制读取。无可用模型时，日历、账本、日记和手动输入仍可使用。
- **发往模型的数据**取决于所用功能。悬浮球聊天发送本次文字、近期对话及当前日期。独立指令助手的模型请求包含指令文字、日期上下文和上一轮结果条数。智能规划发送填写的需求、选定时段内的已占用日程信息，以及勾选的个人信息。账本分析发送选定区间的收支汇总和类别。配置模型后，每日诗句功能也可自动用当天日程及已填写的部分个人资料生成推荐。
- 桌面聊天里的日程和记账草稿需要手动确认。独立指令助手会直接执行部分清楚的指令，例如改期或标记完成。请在真实数据之外先试用操作。

## 参与共创

欢迎用 [Issues](../../issues) 报告问题或提出建议。提交改动前请看[贡献指南](CONTRIBUTING.md)。Bug 截图和日志请使用样例数据。

项目源码采用 [MIT 许可](LICENSE)。

---

Rising is a native macOS desktop calendar, ledger and journal with on-device Mandarin dictation, a configurable chat assistant, and editable planning drafts. Build locally with the macOS SDK and join the project through Issues and pull requests.
