<div align="center">

<img src="assets/icon/app_icon.png" alt="AI Draw Playground" width="112" height="112" style="border-radius: 24px;" />

# AI Draw Playground

**基于 Flutter 的 Android & Windows 跨平台 AI 图像生成与编辑客户端**

[![Flutter](https://img.shields.io/badge/Flutter-3.47%2B-02569B?style=flat-square&logo=flutter&logoColor=white)](https://flutter.dev/)
[![Android](https://img.shields.io/badge/Android-API%2024%2B-3DDC84?style=flat-square&logo=android&logoColor=white)](https://developer.android.com/)
[![Windows](https://img.shields.io/badge/Windows-10%2F11%20x64-0078D6?style=flat-square&logo=windows&logoColor=white)](https://github.com/chen079/AIDrawPlayground/releases)
[![License](https://img.shields.io/badge/license-MIT-10b981?style=flat-square)](LICENSE)

支持 **GPT Image**、**Google Gemini（Nano Banana 2 / Pro / 3）**、**xAI Grok Imagine**、**字节跳动 Seedream**、**New API**、**sub2api（异步）**、**fal.ai** 与 **自定义 HTTP 服务商**。<br>
兼顾移动端与桌面端体验：支持 **Android 后台防断联保活与大图通知**、**Windows 桌面端宽屏多列布局 / 快捷键 / 剪贴板图片粘贴与复制 / 原生安装与便携包**、**参考图角色资产库**、**可视化扩图与前后对比**、**Agent 多轮创作** 与 **本地 SQLite 画廊**。

</div>

---

## ✨ 核心特性

- **Windows 电脑端深度适配**
  - **宽屏响应式多列画廊**：桌面宽屏自动切换 2–3 列任务卡片瀑布流、3–5 列纯图瀑布流，底部输入栏、设置页、Agent 对话与弹窗自动居中收束，支持鼠标拖拽横向列表与右键菜单。
  - **Windows 原生剪贴板与文件交互**：支持复制成品图/参考图到 Windows 剪贴板（兼容位图与文件列表，支持 WebP 自动转 PNG）、`Ctrl+Shift+V` 直接粘贴截图或图片文件为参考图、保存到 `Pictures/AIDrawPlayground` 并一键在资源管理器中定位文件，备份/批量 ZIP 调起系统「另存为」对话框。
  - **桌面端高频快捷键**：
    - `Ctrl+Enter`：提交生成 / 发送 Agent 消息
    - `Ctrl+Shift+V`：从剪贴板粘贴图片作为参考图
    - `Ctrl+F`：快速搜索画廊；`Ctrl+B`：打开角色与风格资产库；`Esc`：关闭搜索/多选/补全浮层
    - 图片灯箱内：`←` / `→` 切换图片与任务、`C` 切换前后对比、`Ctrl+C` 复制图片、`Esc` 退出预览
  - **双形态自动发布**：GitHub Releases 同时提供 **Windows 安装包（`*-windows-x64-setup.exe`）** 与 **免安装便携版（`*-windows-x64-portable.zip`）**，应用内自动检测并直链下载对应平台安装包。
- **Android 优先的后台保活（防绘图断联）**
  - 绘图或 Agent 多轮生成开始时，自动启动 Android 原生 `ForegroundService`（`foregroundServiceType="dataSync"`），通知栏实时展示运行中的任务数与已耗时。
  - 通过原生 Kotlin `MethodChannel` 在生成期间持有 `PARTIAL_WAKE_LOCK` 与 `WIFI_MODE_FULL_LOW_LATENCY`，防止切后台或息屏进入 Doze 模式导致长连接 / SSE 流式生图中断。
  - 所有任务结束后自动停止前台服务并释放锁，零待机耗电；设置页内置「后台保活诊断」，一键引导开启通知权限与忽略电池优化。
  - 针对异步队列接口（`fal.ai`、`sub2api-async`、自定义异步服务商），任务 ID 持久化在本地 SQLite 中，即便进程被系统回收或网络重连，重新打开应用也会自动继续轮询并取回成品图。
- **生成完成富媒体通知**
  - 基于 `flutter_local_notifications` 实现独立通知渠道（完成 / 失败），适配 Android 13+ 运行时通知权限。
  - 绘图完成后直接在通知栏以 `BigPictureStyle` 展示生成图片缩略图与耗时，点击通知直达对应任务详情页。
  - 支持灵活策略：始终通知 / 仅在后台时通知 / 关闭。
- **多模型、多服务商与自定义 HTTP 接入**
  - 内置支持 OpenAI / OpenAI 兼容（Images API & Responses API）、Google Gemini（含流式思考图预览、Google Search / Image Search Grounding、Nano Banana 3 硬遮罩与 SVG 分层）、xAI Grok、字节跳动 Seedream、New API、sub2api（异步）及 fal.ai；提供一键导入预置服务商模板（APIMart、摸鱼 AI、JuCodex、MaruCode、Sublyx 等）。
  - 兼容 `gpt_image_playground` 的自定义 HTTP 服务商 JSON 模板（支持 `modelOverrides`、`$profile.*`、`$prompt`、`$params.*`、`$inputImages.*`、同步响应与异步轮询），支持一键拉取服务商模型列表。
- **图床 API 自动上传获取直链**
  - 内置适配 **Lsky Pro（兰空图床）**、**Chevereto**、**SM.MS**、**ImgBB**、**EasyImages（简单图床）**、**Cloudflare ImgBed / Telegraph** 及 **自定义 Multipart 图床**。
  - 启用后，编辑参考图/遮罩时自动上传获取公网 HTTP 直链（按 SHA-256 自动缓存去重），完美适配不支持直接传 Base64 图片的供应商；同时支持在图片灯箱中一键上传成品图并复制直链。
- **从生成到精修**
  - 支持多张参考图（相册多选 / **通过图片直链批量添加** / 相机拍照 / 画廊图片复用 / **系统相册单选、多选或多相册分享导入**），支持输入框 `@图N` 精确引用、**参考图角色分工**（主体 / 画风 / 场景 / 构图 / 配色）与坐标打点评论标注。
  - 内置 **角色与风格资产库**：支持从本机相册一次勾选整册/多册导入或由系统分享多相册自动按相册名称分库，库内可自由勾选若干张作为参考资产（引用角色时仅附带勾选的子集），支持单库独立开启「引用时自动存入生成图」（多库同开时可在输入框任选目标库），并与图床 SHA-256 缓存无缝联动免重复上传。
  - 内置触控友好的 **可视化扩图（Outpaint）**、**前后滑动对比（Before / After Split Slider）**、**局部遮罩编辑器（Mask Editor）** 与 **自由画板标注（Sketch Board）**，自动适配 OpenAI Alpha 透明洞遮罩与 Gemini Nano Banana 3 二值遮罩格式。
  - 内置 **提示词自动补全（TagComplete）**：内嵌 14 万+ Danbooru 词库、别名跳转、质量标签、咒语补全（`<c:`）、中文翻译检索、常用词排序及自定义 CSV / 翻译表导入。
  - 支持 **纯图瀑布流视图与多维筛选**（画幅方向 / 文生图或含参考图 / 时间范围 / 模型 / 服务商）、流式生图预览（SSE，失败保留中间图）、本地透明去背（保留去背前原图对照）、多提示词批量提交（排队 / 并发 / 限并发 + 实时进度条与停止按钮）、画廊多选（全选 / 反选 / 批量归类 / 批量存相册 / 打包 ZIP）、一键清理失败任务、一键隐私模式、模型搜索与过旧模型识别、Android 原生复制图片到剪贴板。
  - 任务详情页支持查看原始图片链接与接口原始响应 JSON、下载失败的远端图片单独重试下载、Google Search / Image Search 溯源来源、请求/实际生效参数差异高亮与跨任务切换。
- **Agent 多轮创作**
  - 支持自然语言多轮对话生图与连续修图、消息分支编辑与切换、联网搜索快捷开关，支持 `native` / `hybrid` 模式与独立文本/图像配置，生成结果同步归档至本地画廊。
- **多设备双向增量同步（云同步 & 局域网直连）**
  - **云端同步**：支持 S3 兼容存储（Cloudflare R2 / OSS / COS / MinIO，AWS SigV4）与标准 WebDAV（Alist / Nextcloud / 坚果云 / NAS），支持一键复制/粘贴云同步配置口令，免手机手打密钥。
  - **局域网 Wi-Fi 高速直连（LAN Sync）**：内置轻量局域网 HTTP 同步服务与 6 位安全配对码，同 Wi-Fi 下手机与电脑无需公网和云盘即可一键高速双向合并。
  - **画廊 + 资产库全量/精选同步**：统一增量合并画廊任务、收藏夹、Agent 对话、角色/风格资产库与跨库套组；资产库支持「全部资产图」或「仅同步勾选的参考图（省空间）」两档，并与电脑直连本地文件夹无缝双向桥接（同名库自动归并、手机新增图片自动落盘到电脑关联目录）。
  - 设置页内置本地图片与 SQLite 空间占用统计，支持配置分享链接导入导出（含字段级差异预览）、中英双语切换、应用内 GitHub Releases 更新检查及按项导出/导入/清空本机数据。

---

## 🛠️ 技术栈与核心三方库

本项目遵循“优先复用成熟开源库，不重复造轮子”原则：

| 模块 | 使用的开源库 |
|------|--------------|
| 状态管理 | [`flutter_riverpod`](https://pub.dev/packages/flutter_riverpod) |
| 网络请求 / SSE 流式 / Multipart | [`dio`](https://pub.dev/packages/dio) |
| Android 前台服务保活 | [`flutter_foreground_task`](https://pub.dev/packages/flutter_foreground_task) + 原生 Kotlin WakeLock / WifiLock |
| 本地通知（支持大图预览） | [`flutter_local_notifications`](https://pub.dev/packages/flutter_local_notifications) + [`permission_handler`](https://pub.dev/packages/permission_handler) |
| 本地数据库与存储 | [`sqflite`](https://pub.dev/packages/sqflite), [`sqflite_common_ffi`](https://pub.dev/packages/sqflite_common_ffi), [`path_provider`](https://pub.dev/packages/path_provider), [`crypto`](https://pub.dev/packages/crypto) |
| 相册读写 / 分享 / 预览 / 瀑布流 | [`image_picker`](https://pub.dev/packages/image_picker), [`gal`](https://pub.dev/packages/gal), [`photo_view`](https://pub.dev/packages/photo_view), [`share_plus`](https://pub.dev/packages/share_plus), [`flutter_staggered_grid_view`](https://pub.dev/packages/flutter_staggered_grid_view) |
| 图像处理与渲染 | [`image`](https://pub.dev/packages/image), [`flutter_svg`](https://pub.dev/packages/flutter_svg), [`flutter_markdown_plus`](https://pub.dev/packages/flutter_markdown_plus) |
| 备份与屏幕常亮 | [`archive`](https://pub.dev/packages/archive), [`file_picker`](https://pub.dev/packages/file_picker), [`wakelock_plus`](https://pub.dev/packages/wakelock_plus) |

---

## 🚀 本地开发与构建

### 环境要求

- Flutter SDK `3.44+`（Dart `3.12+`）
- Android SDK（API 24+，推荐 Android Studio / JDK 17+）

### 运行与测试

```bash
# 安装依赖
flutter pub get

# 静态分析
flutter analyze

# 运行单元与组件测试
flutter test

# 在连接的 Android 设备上运行
flutter run
```

### 构建 Android APK

```bash
# Debug APK
flutter build apk --debug

# Release APK（按 ABI 分包以减小体积）
flutter build apk --release --split-per-abi
```

构建产物位于 `build/app/outputs/flutter-apk/`。

### 构建 Windows 桌面版

```powershell
flutter config --enable-windows-desktop
flutter build windows --release
```

构建产物位于 `build/windows/x64/runner/Release/`，可使用 [windows/packaging/installer.iss](windows/packaging/installer.iss) 通过 Inno Setup 6 打包安装程序。

### GitHub Actions 自动构建与发布

仓库已配置 [Build & Release (Android & Windows)](.github/workflows/android-build.yml) 双端并行工作流：
- 推送到 `main` 分支：并行运行 `build-android`（`ubuntu-latest`，含静态分析、单元测试与分 ABI 正式签名 APK 构建）与 `build-windows`（`windows-latest`，构建 x64 便携版 ZIP 与 Inno Setup 安装包 EXE），并上传至 Actions Artifacts。
- 推送 `v*` 标签（例如 `git tag v1.6.0 && git push origin v1.6.0`）或在 Actions 页面手动点击 **Run workflow** 并填写 `release_tag`：双端构建完成后由统一 `release` 任务汇总 Android APK、Windows Setup EXE、Windows Portable ZIP 与 `SHA256SUMS.txt` 并发布/更新对应的 GitHub Release。

---

## ⚙️ Android 后台保活建议

为确保在使用高耗时模型（如 4K / 多图 / 复杂推理生图）切出应用或锁屏时不断联，建议首次安装后进入应用内 **「设置 → Android 原生后台保活与通知」**：

1. 点击 **「通知权限」** 授权通知，以便显示前台保活状态与成图预览通知。
2. 点击 **「忽略电池优化」**，避免国产 ROM / Android Doze 强行挂起后台网络。

---

## 🙏 致谢 (Acknowledgements)

本项目的设计灵感、多服务商协议适配方案、参数规范与交互细节深度参考了以下优秀开源项目，特此诚挚致谢：

- **[CookSleep/gpt_image_playground](https://github.com/CookSleep/gpt_image_playground)**（MIT License）—— 本项目的核心参考库，参考了其多服务商配置体系（OpenAI Images/Responses、Google Gemini Nano Banana、xAI Grok、字节跳动 Seedream、New API、sub2api-async、fal.ai 与自定义 HTTP 服务商模板）、移动端卡片与底部参数面板交互设计以及遮罩/画板/Agent 创作理念。
- **[DominikDoom/a1111-sd-webui-tagcomplete](https://github.com/DominikDoom/a1111-sd-webui-tagcomplete)**（MIT License）—— 提示词自动补全（TagComplete）引擎与内置 Danbooru 标签词库、质量词、咒语（Chants）、分类配色与翻译 CSV 规范的参考项目。
- **[Flutter](https://flutter.dev/)** 及上述所有优秀的 Dart / Flutter 开源社区库维护者。

---

## 📄 License

本项目基于 [MIT License](LICENSE) 开源。
