# 本地化

应用提供英文（`en`）和简体中文（`zh-Hans`）。在“MacPref → 设置 → 通用”中选择“跟随系统 / English / 简体中文”，立即生效并在重启后保留。默认遵循 macOS 的首选语言顺序，不支持的语言回退到英文，其他中文变体使用简体中文资源。应用使用自己的 `interfaceLanguage` 偏好。

维护操作期间禁用语言选择。切换后刷新界面、菜单中的自有文案、AppKit 搜索占位提示和服务描述，并通过语言版本号丢弃旧语言的异步读取。导航、选择和文件路径保持稳定；临时操作结果栏收起，历史备份诊断保留原语言。macOS 自带菜单项目和 Finder 显示名称遵循 macOS 的单应用语言设置。

## 资源与调用

- `Sources/MacPrefCore/Resources/{language}.lproj/Localizable.strings`：界面、菜单、辅助功能、服务错误和操作反馈，共享同一个资源包。
- `Localizable.stringsdict`：项目、文件、数据源和词条等数量文案，使用系统的单复数规则。
- `Resources/{language}.lproj/InfoPlist.strings`：应用的显示名称。
- `Sources/MacPrefCore/Localization.swift`：语言匹配、资源读取、插值、数量和日期格式化。

普通文案使用可读的源语言作为稳定键。动态值使用 Swift 插值，插值内容不会进入资源键或被当作格式串执行：

```swift
Text(L10n.tr("后台项目"))
Text(L10n.tr("选择 \(item.name)"))
Text(L10n.count(.backgroundFiles, record.files.count))
```

第二行对应资源键 `选择 %1$@`。译文可以用 `%1$@`、`%2$@` 调整参数位置，必须保留参数数量和类型。数量文案应新增 `L10n.Count` 项及两份 `.stringsdict` 规则，不用字符串拼接模拟英文单复数。

日期通过 `L10n.date` 使用界面语言和当前地区格式化；字节大小使用系统格式化工具。文件名、路径、输入法词条、系统提供的输入源及应用名称保持原始内容。备份枚举值、ID、目录与协议操作名不翻译。已保存的历史诊断文本保留当时的语言，不改写备份内容。

按次执行的管理员 helper 通过类型化请求接收当前语言，使用同一份资源，不读取用户的任意资源路径。打包脚本把共享资源包和显示名称资源复制到应用内，主程序与 helper 都从应用内读取，可整体移动应用。

## 添加语言

1. 复制现有语言的 `.lproj` 目录，翻译完整文案、数量规则和显示名称。
2. 在 `L10n.supportedLanguages` 和 `resolve` 中补充语言匹配，在工程的打包脚本中声明并复制新语言。
3. 扩展本地化测试的目录比较和该语言的数量断言，运行 `bash scripts/test.sh`。
4. 使用隔离预览复核长文案、最小窗口、弹层、搜索与辅助功能，不修改真实维护数据。

当前测试还会扫描三个运行目标的 Swift 源文件，拒绝未经过 `L10n.tr` 的中文文案和没有英文资源的键，并检查格式参数、0/1/2 数量、语言回退、动态值与 helper 语言传递。

预览可固定语言，不修改系统或正式应用的偏好：

```sh
swift build --product FixtureBuilder
.build/debug/FixtureBuilder
bash scripts/build.sh --preview /private/tmp/macpref-fixture-…/Home --language en
# 或使用 --language zh-Hans
```

`--language` 仅固定隔离预览的启动语言，之后仍可在界面切换；检查重启持久化时不传此参数。正式应用使用内置选择，默认跟随 macOS。
