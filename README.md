# RetroEngine

基于 Flutter 的 **RetroEngine 游戏库管理 + ScreenScraper 自动搜刮 + 模拟器启动工具**，仅面向 Android。

[GitHub 仓库](https://github.com/BanBrick-zhang/RetroEngine) · [问题反馈](https://github.com/BanBrick-zhang/RetroEngine/issues) · 当前版本：`0.1.7`

RetroEngine（pubspec 包名 `retroengine`）直接读写设备共享存储中的游戏库目录，识别各平台 ROM 与 `savedeck.toml`，并从 ScreenScraper.fr 拉取封面（box-2D）、视频、简介、开发商、发售日期及 wheel、box-texture、box-3D、support-2D、fanart、mixrbv 等资源，写回配置与 `media/` 目录；同时可以按平台或单个游戏指定模拟器并直接拉起游戏，配套云存档与游玩统计。

## 一、功能

- **游戏库**：绑定游戏库总目录后自动扫描各平台子目录，识别 ROM；无 `savedeck.toml`
  时按扩展名自动生成条目，搜刮或保存时自动创建配置文件。「游戏库」标题与平台标签
  合并为顶部同一行，平台可横向滚动切换；右上角可在**轮播图**与**网格**两种视图间
  切换，选择会被记住。
  - 轮播视图横屏时按可用宽度计算卡片宽高与卡片间距，中心卡片左右紧贴着前后两张，
    同屏可见多张封面（居中卡 + 左右各一张），不再「一页只显示一张」；竖屏卡片
    上下排列封面与简介，保证首屏完整可见。
  - 网格卡片封面区使用固定比例 + `BoxFit.contain`，GB/GBA 的 1:1、横版 4:3 与竖版
    海报等任意比例封面都能完整显示、不被裁切，卡片尺寸随列宽与平台自适应。
  - 卡片统一带阴影、按压缩放反馈与翻页缩放淡入动画；底部按键提示条两端对称展示，
    显示时机由设置页的「手柄按键提示」统一控制（自动 / 始终 / 关闭），
    提示条本身不再提供关闭按钮。
- **次级菜单**：左上角菜单按钮滑出侧栏（横屏约占 1/4 屏宽），依次为账号、
  游戏生涯、云存档、设置选项；账号页展示 ScreenScraper 账号状态并可跳转设置。
- **游戏详情**：只读展示，所有修改都通过右上角「编辑」弹窗完成。左侧显示 box2D
  封面、名称、元信息与简介，右侧依次轮播全家福（mixrbv）、游戏视频、wheel、
  box-texture、support-2D、fanart、box-3D；有同人图时整页以虚化同人图铺底。
  按**可用宽度**分档布局：`< 600` 为封面 +「信息 / 媒体」两个 Tab，
  `600 ~ 900` 左右分栏，`>= 900` 分栏加宽。横屏高度紧张时信息栏进一步收窄、留白压到最小，把横向空间
  让给媒体轮播，信息栏只保留封面 / 名称 / 操作行 / 统计 / 简介。操作行固定为
  「启动游戏」主按钮 +「收藏」「通关」两个图标开关（与库页面状态同步），
  存档映射、云同步、启动诊断与编辑仍收在 AppBar 的溢出菜单里。
- **编辑游戏**：详情页右上角「编辑」弹窗内统一完成——名称、ROM 路径、排序、开发商、
  发售日期、封面、视频、各类附加资源路径、启动指令、UUID、简介均可编辑；
  横屏/宽屏下基本信息与媒体资源分两列并排显示，减少纵向滚动；「手动搜刮」按钮
  置于弹窗顶部，可随时点击。可单独删除封面图片、视频、附加图片资源或简介；
  保存时可开启按游戏名同步重命名 ROM（保留扩展名）与 media 媒体目录。
- **启动设置（编辑弹窗内）**：原先散落在详情页左侧的模拟器信息与 ROM 路径已全部
  收敛到这里——顶部显示所属平台与 ROM 绝对路径（随输入即时更新），下面可修改
  **平台默认模拟器**，以及单独设置**本游戏启动模拟器**（可选择跟随平台默认，
  或单独指定模拟器 / 核心 / 启动参数）。游戏的独立设置按稳定 ID 保存，改名或
  换 ROM 后自动迁移，删除游戏时一并清理；弹窗内改动点「保存」才写盘，取消不影响配置。
- **手动搜刮**：按名称搜索并选择候选，可勾选全部 11 类内容（默认开发商、发行日期、
  box2D、简介、视频）；任务提交后在后台下载，编辑弹窗与详情页均可查看进度条，
  不阻塞其他操作。
- **设置**：入口在左上角次级菜单的「设置选项」，左侧分组导航依次为游戏库、
  外观与动效、搜刮与翻译、详情页、高级与关于，包含游戏库目录与扫描状态、
  ScreenScraper 账号（开发者凭据仅构建期注入，应用内不可填写）、翻译 KEY、
  搜刮选项、详情页展示内容、主题与字号、动效强度、手柄按键提示策略与按键映射、
  配置备份与恢复默认等。内容区在宽度足够（≥640）时改为**双列**：矮卡片并排，
  只有带路径、长列表或多按钮的卡片独占整行，纵向空间不再被大量留白占满。
- **添加 ROM**：源文件若已在目标平台目录内则直接引用，不再重复复制；添加后自动打开
  编辑弹窗便于立即搜刮。
- **操作适配**：以横屏为主要使用场景，竖屏为次要场景，各页面横屏均做了
  分栏/多列适配；无底部导航栏，默认进入游戏库，支持手柄/键盘方向键焦点导航。
- **权限引导**：绑定目录后检测真实读写权限，可直达系统「所有文件访问权限」页面；
  授权返回应用后自动重新读取，无需重新选择目录。

## 二、快速开始

```bash
git clone https://github.com/BanBrick-zhang/RetroEngine.git
cd RetroEngine
git checkout 0.1.4
flutter pub get
flutter build apk
```

产物：`build/app/outputs/flutter-apk/app-release.apk`。

### 1. 环境要求

- Flutter 3.50.1（Dart 3.14）
- JDK 17 或更高（AGP 9.x + Gradle 9.x 的硬性要求，JDK 11 已无法构建）
- Android SDK Platform 36（Android 16）/ Build-Tools 36.0.0
- Android NDK 由 Flutter 自动下载（r28c，满足 16 KB 页对齐要求）

构建配置（`android/`）：

| 项 | 值 |
| --- | --- |
| Gradle | 9.5.0 |
| AGP | 9.3.1 |
| Kotlin | 2.4.20 |
| compileSdk / targetSdk | 36 |
| minSdk | 24 |

> `targetSdk = 36` 满足 Google Play 2026 年对新应用与更新的目标 API 要求；
> Flutter 3.24 之后引擎原生库已按 16 KB 页大小编译，配合 NDK r28 可在
> Android 15+ 的 16 KB 页设备上运行。

### 2. 一次性环境准备（新环境参考）

```bash
# JDK 17+
sdk install java 17.0.13-zulu

export ANDROID_HOME=/opt/android-sdk
yes | $ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager --sdk_root=$ANDROID_HOME --licenses
$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager --sdk_root=$ANDROID_HOME \
  "platform-tools" "platforms;android-36" "build-tools;36.0.0"

flutter config --android-sdk /opt/android-sdk
flutter doctor
```

> 说明：
> - 当前 release 包使用 debug 签名（模板默认配置），正式发布前请在
>   `android/app/build.gradle.kts` 中配置自己的签名。
> - 若构建报仓库解析失败，检查 `/root/.gradle/init.gradle` 是否注入了自定义
>   maven 仓库——Gradle 9 默认「以 settings 仓库为准」，会被这类脚本干扰。

### 3. 运行测试

```bash
flutter test
```

## 三、目录结构（仅 Android）

```
.
├── android/                          Android 平台工程（唯一构建目标）
│   └── app/src/main/kotlin/com/retroengine/app/MainActivity.kt  权限 / 启动 MethodChannel
├── assets
│   └── screenscraper_systems.json    平台 systemeid 映射表
├── lib
│   ├── main.dart                     入口：游戏库单页 + 侧边菜单，全局后台进度面板
│   ├── theme.dart / theme_controller.dart   毛玻璃设计系统与主题切换
│   ├── models                         游戏库、模拟器、云存档、游玩统计、设置等数据模型
│   ├── data
│   │   ├── platform_extensions.dart  ES-DE 平台扩展名表
│   │   ├── emulator_catalog.dart     内置模拟器目录
│   │   ├── pinyin_initials.dart      拼音首字母检索表
│   │   └── screenscraper_systems.dart  平台映射表加载器
│   ├── services
│   │   ├── toml_service.dart         savedeck.toml 解析与序列化
│   │   ├── library_service.dart      文件系统、权限、ROM 扫描、哈希、下载
│   │   ├── library_controller.dart   游戏库内存快照与全局刷新通知
│   │   ├── screenscraper_service.dart  ScreenScraper API v2 客户端
│   │   ├── emulator_service.dart     平台默认模拟器配置与启动
│   │   ├── game_emulator_service.dart 单个游戏的模拟器 / 核心 / 启动参数覆盖
│   │   ├── emulator_preflight.dart   启动前依赖检查（ROM / 核心 / BIOS / 权限）
│   │   ├── playtime_service.dart / playtime_meter.dart  游玩时长统计
│   │   ├── cloud_save_service.dart / webdav_service.dart  云存档与 WebDAV
│   │   ├── preferences_service.dart   设置持久化（密码走加密存储）
│   │   ├── secure_store.dart          Keystore/Keychain 加密存储与明文迁移
│   │   ├── background_scrape_service.dart  后台搜刮队列与进度
│   │   └── version_service.dart       读取 pubspec 版本号
│   ├── screens                       游戏库 / 详情 / 设置 / 账号 / 云存档 / 生涯 / 任务中心等
│   └── widgets
│       ├── game_edit_dialog.dart     游戏编辑弹窗（含资源路径、启动设置与搜刮）
│       ├── game_emulator_override_dialog.dart  单游戏启动设置弹窗
│       ├── library_carousel.dart     游戏库轮播图视图
│       ├── library/game_card.dart    游戏库网格卡片
│       ├── settings/settings_nav.dart  设置页分组导航
│       ├── video_preview.dart        内嵌视频播放
│       └── permission_dialog.dart    权限引导
├── test                              单元测试与组件测试（含横屏 / 小屏 / 大字号溢出）
├── tool/fetch_screenscraper_systems.dart  平台映射表生成脚本
├── pubspec.yaml
└── README.md
```

## 四、游戏库结构约定

```
<游戏库根目录>/
└── GBA/
    ├── savedeck.toml
    ├── 游戏A.gba
    └── media/
        └── 游戏A/
            ├── cover-7ca294ab-8018-45cd-9fc7-481d6b504bb3.png
            └── video-7ca294ab-8018-45cd-9fc7-481d6b504bb3.mp4
```

> 搜刮下载的媒体文件统一以 `<资源类型>-<游戏 UUID>.<扩展名>` 命名，
> 同时兼容旧版本无 UUID 的 `cover.png` / `video.mp4` 等文件。

`savedeck.toml` 示例：

```toml
format_version = 1
platform = "GBA"
sort = "002"

[[games]]
name = "示例游戏"
file = "示例游戏.gba"
id = "7ca294ab-8018-45cd-9fc7-481d6b504bb3"
description = "游戏简介"
cover = "media/示例游戏/cover-7ca294ab-8018-45cd-9fc7-481d6b504bb3.png"
video = "media/示例游戏/video-7ca294ab-8018-45cd-9fc7-481d6b504bb3.mp4"
developpeur = "Square"
dates = "1994-04-02"
wheel = "media/示例游戏/wheel-7ca294ab-8018-45cd-9fc7-481d6b504bb3.png"
box-texture = "media/示例游戏/box-texture-7ca294ab-8018-45cd-9fc7-481d6b504bb3.png"
box-3D = "media/示例游戏/box-3D-7ca294ab-8018-45cd-9fc7-481d6b504bb3.png"
support-2D = "media/示例游戏/support-2D-7ca294ab-8018-45cd-9fc7-481d6b504bb3.png"
fanart = "media/示例游戏/fanart-7ca294ab-8018-45cd-9fc7-481d6b504bb3.jpg"
mixrbv = "media/示例游戏/mixrbv-7ca294ab-8018-45cd-9fc7-481d6b504bb3.png"
```

解析器兼容 UTF-8 / GBK 编码、多行字符串与内联表写法，未识别字段会原样保留。

## 五、ScreenScraper 搜刮

源码与安装包中**不包含**任何 ScreenScraper 开发者凭据。ScreenScraper 的 API 要求
每个调用方携带一对 `devid` / `devpassword`，这属于**使用者自己**的凭据：在
[screenscraper.fr](https://www.screenscraper.fr/membreinscription.php) 注册开发者账号
（免费）后即可获得。

- 首次使用请到「设置 → ScreenScraper 账号」填写**开发者 ID** 与**开发者密码**，
  保存后即可搜刮与「测试连接」；
- 开发者密码保存在加密存储（Android Keystore / iOS Keychain）中，不写入普通
  SharedPreferences，也不进入系统备份；
- 未填写时搜刮入口会提示引导，而不是回落到任何内置账号——这样每个使用者消耗的是
  自己的配额，也不会因为某个共享账号被封禁而导致全体不可用。

个人 ScreenScraper 账号（用户名，非邮箱）为**可选**，填写后可提升配额，留空则匿名访问。

搜刮流程：

1. 平台 `systemeid` 来自 `assets/screenscraper_systems.json`，该文件由
   `systemesListe.php` 生成，可运行
   `SS_DEV_ID=<devid> SS_DEV_PASSWORD=<devpassword> dart run tool/fetch_screenscraper_systems.dart` 刷新
   （脚本仅开发期使用，凭据不会进入应用）；
2. 用 `jeuRecherche.php` 按 `recherche` + `systemeid` 搜索，结果全部展示供用户手动选择；
3. 选定后通过 `jeuInfos.php` 获取完整详情：box-2D 封面、`video-normalized` 视频、
   简介（默认 en）、开发商（`developpeur`）与发售日期（`dates`，优先 jp、us），以及
   `wheel`、`box-texture`、`box-3D`、`support-2D`、`fanart`、`mixrbv` 资源；
4. 资源以标签名保存为 `media/<游戏名>/wheel.png`、`box-texture.png`、`fanart.jpg` 等，
   并在 `savedeck.toml` 的 `[[games]]` 中以 `wheel`、`box-texture`、`fanart` 等键引用。

设置页「测试连接」调用 `ssuserInfos.php` 校验凭据，失败时显示脱敏的请求诊断信息。

## 六、翻译（可选）

手动搜索、游戏名与简介支持翻译，使用接口盒子（apihz.cn）聚合翻译接口：

- 开发者 ID `10021309` 已内置，只需在「设置 → 翻译」填写通讯 KEY；
- 含中文时译为英文（便于搜索），否则译为中文（便于名称/简介阅读）；
- 翻译结果会写回输入框，可手动修改后再搜索或保存到 `savedeck.toml`；
- 长简介会自动按句分段（单段不超过 1200 字符），段间留出间隔以适配免费账号
  约 10 次/分钟的频次限制。

## 七、Android 权限说明

- 需声明并使用 `MANAGE_EXTERNAL_STORAGE`（所有文件访问权限），该权限无法通过运行时
  弹窗授予，只能跳转系统设置页开启。
- 绑定目录后应用会引导跳转「特殊应用权限 → 所有文件访问权限」；开启后返回应用，
  目录已自动保存，会自动重新扫描，无需重新选择。

## 八、版本记录

### 0.1.7

- 设置页重构为「一项一行、整行等宽、默认折叠」的折叠列表，折叠时右侧显示当前值；
  「外观与可读性」拆成独立单项，折叠状态下一屏能看全所有入口。
- 新增设置项：字体大小档位（按比例缩放全局排版）、网格视图密度（每行卡片数）、
  顶部「最近游玩 / 收藏 / 已安装应用」分类组合、选项菜单形态（常驻图标栏 / 悬浮按钮）、
  后台任务进度条显隐、轮播背景是否跟随同人图、详情页是否用同人图铺底。
- 背景模糊度拆成「主界面背景」与「详情页背景」两组；上层开关关闭时滑块变为禁用置灰
  而不是隐藏，位置不跳动。
- 游戏详情：同人图整页铺底，顶部叠深色渐变、标题加投影、返回按钮加半透明圆底；
  长游戏名收小字号、工具栏压矮；启动入口只保留信息栏主按钮，收藏 / 通关 / 同步 /
  编辑收进溢出菜单；铺底层放在 `Scaffold` 之外，状态栏区域不再留白边。
- 游戏库：背景层与内容层改为常驻同层，切换背景只替换底层，不再整页重建造成闪烁、
  翻页失效；没有开发商 / 发售日期的卡片补一行占位，同一行卡片高度与文字位置对齐。
- 侧边菜单：所有入口（含「设置」「关于」）统一使用同一前景色，不再单独套强调色。
- 搜刮选项：按「语言 / 内容 / 保存」分块，字段选择改为三栏胶囊按钮，标题行新增已选
  计数与全选 / 清空快捷键。
- 配置备份格式升至 `v2`，新增 `credentials` 段（ScreenScraper 账号、翻译 Key 与
  WebDAV 服务器信息，密码仍需从安全存储读写）；导入兼容 `v1` 备份。
- 版本号升至 `0.1.7+17`。

### 0.1.6

- 游戏库：新增「已安装应用」虚拟分类，列出手机中可启动的应用并可直接启动；图标由
  原生侧落盘为 PNG 后回传路径，避免上百张图标以 Base64 走通道。标签顺序为
  最近游玩 → 收藏 → 已安装应用 → 各平台。
- 游戏库：轮播背景跟随中间卡片的同人图；首 / 尾页继续滑动会按标签顺序切换，
  并从对应端点开始展示；切换标签时轮播瞬时切换，不再新旧两张封面叠在一起。
- 游戏库：平台状态收敛到顶部标签的图标上，首次选中时轻提示一次，内容区不再压提示条，
  各标签下的轮播卡片尺寸保持一致；网格每行卡片数可在设置中选择（0 为自动）。
- 网格卡片：封面改为裁切填满，只保留右上角累计游玩时长与底部游戏名、开发商、发售日期。
- 主界面：后台搜刮进度改为右侧悬浮竖条，内容层为其让出通道，不再占用顶部整行；
  搜刮全部结束后自动全量重扫游戏库，媒体与 toml 改动无需手动刷新。
- 新增软键盘回声条：键盘弹出时在屏幕顶部镜像当前输入框的内容与光标 / 选区，
  解决搜索、编辑游戏等页面输入框被输入法遮挡后看不到输入的问题。
- 设置：新增自定义主题色色盘，任意色值都能作为主题色；新增主界面背景图与详情页
  同人图背景的模糊度滑块（0–100%，拖动即时预览）；游戏库分组默认折叠。
- 设置：搜刮字段改为双列勾选网格，宽卡片两列、窄屏自动单列；配置备份支持手动
  选择导出目录，同名文件追加序号、不覆盖旧备份。
- 侧边菜单 / 常驻图标栏：入口按可用高度均分，一屏内放下全部入口，
  「设置」在上、「关于」压在最下侧。
- 主题：背景光斑改为极淡的主题色晕染，浅色主题下不再冲淡标题与图标。
- 版本号升至 `0.1.6+16`。

### 0.1.5

- 云存档：页面重构，WebDAV 服务器配置默认折叠，只在需要修改账号时展开，首屏不再被
  输入框占满；同步进度卡片改用固定 key，列表子项增删时不会把展开状态错位到别的卡片。
- 云存档：新增「云端存档文件」浏览，递归列出 WebDAV 上的文件与目录，支持二次确认后
  手动删除单个文件或整个目录。
- 账号：新增「删除账号云端数据」，退出登录后可清理远端残留数据；云端统计改为标题在上、
  数值在下，长标题不再把数值挤到不同位置或造成溢出。
- 设置：新增「存储分析」分区入口，可直接跳转存储分析页；设置导航补齐分组说明，
  配置导出 / 导入与恢复默认设置的提示统一。
- 侧边菜单：支持固定在底部的入口（关于 / 设置），左右等宽排列，不随列表滚动；
  面板改为完全不透明，避免库页顶部标签透出形成色带。
- 游戏库：收敛视图切换的图标判断逻辑；新增「选项」菜单常驻设置，开启后左侧显示纯图标
  栏，点击直接进入对应界面；有搜索或筛选时轮播自动回退为网格。
- 游戏库：手柄「上一款 / 下一款」改由页面统一解析，焦点停在标题栏按钮时也能翻页；
  A / B / X / L / R / START 语义细化，搜索框与底部面板额外响应手柄返回与搜索键。
- 游戏详情：累计时长 / 启动次数 / 最近游玩上移到标题行右侧，按可用宽度自动降级；
  新增「存档时间」卡片（云同步时间 + 本地存档修改时间），窄栏改用短时间格式。
- 编辑游戏：弹窗改为双列卡片式分组（基本信息 / 启动设置 / 封面与视频 / 详情信息 /
  其它媒体），搜刮缩略图统一走 HTTPS 并限制解码尺寸。
- 主界面：后台搜刮进度条压缩为一行细条，内置取消 / 重试入口，不再占整块横向空间。
- 设置：侧栏与内容列首行对齐，矮屏压缩行距，选中与焦点两种状态用不同描边区分。
- 构建：APK 仅打包 `arm64-v8a`，避免第三方 AAR 带入的多架构 so。
- 测试：新增编辑弹窗布局、轮播与侧边菜单不透明度测试；金标失败产物目录加入忽略。
- 主题配色微调；版本号升至 `0.1.5+15`。

### 0.1.4

- 游戏库：移除列表视图，只保留轮播图与网格两种视图；轮播视图横屏按可用宽度换算
  卡片尺寸与间距，前后卡片紧贴中间卡片、同屏可见多张，不再「一页只显示一张」。
- 游戏库：网格卡片封面区改为固定比例 + `BoxFit.contain`，任意比例封面都能完整显示、
  不被裁切，卡片尺寸随列宽自适应。
- 游戏库：底部按键提示条去掉关闭按钮，只由设置页「手柄按键提示」（自动 / 始终 /
  关闭）控制显示时机，提示项改为两端对称分布。
- 游戏库：移除批量选择，工具栏与底栏分别只承担搜索 / 筛选 / 视图切换与按键提示。
- 游戏详情：重构横屏布局，信息栏收窄、留白压到最小，把横向空间让给媒体轮播；
  原先左侧的模拟器信息与 ROM 名称移入「编辑游戏」，详情页只保留封面、名称、
  操作行、统计与简介，其余操作收进溢出菜单。
- 游戏详情：收藏与通关从溢出菜单移到启动按钮右侧，成为并排的图标开关；
  去掉同人图铺底上的压暗蒙版，并缩小游戏名称字号，信息栏更紧凑。
- 编辑游戏：新增「启动设置」分区，显示平台与 ROM 绝对路径，可修改平台默认模拟器，
  也可单独指定本游戏使用的模拟器 / 核心 / 启动参数（或跟随平台默认）。
- 设置：内容区在宽屏下改为双列排布，矮卡片并排显示，长卡片独占整行，减少纵向留白。
- 版本号升至 `0.1.4+14`。

### 0.3.0

- 工具链升级：Flutter 3.50.1 / Dart 3.14、Gradle 9.5、AGP 9.3.1、Kotlin 2.4.20，
  JDK 要求提升到 17+，`compileSdk` / `targetSdk` 升到 36，`minSdk` 24，
  满足 Google Play 2026 目标 API 要求与 Android 15+ 的 16 KB 页兼容。
- 密码与 API Key 改用 `flutter_secure_storage`（Android Keystore / iOS Keychain），
  首次读取时自动把旧的明文 SharedPreferences 值迁移并删除明文。
- 关闭系统自动备份（`allowBackup=false`）并补充 cloud-backup / device-transfer
  排除规则，凭据不会再进入备份或换机迁移。
- ScreenScraper 开发者凭据不再随包分发，改由用户在「设置 → ScreenScraper 账号」
  自行填写（加密保存），避免共享账号配额耗尽与被逆向提取。

### 0.2.0

- 云存档支持 WebDAV 上传、下载与双向同步，新增云存档页面与冲突处理。
- 设置页新增云存档、翻译与账号分区，偏好持久化改为异步读写。

### 0.1.2

- 新增模拟器管理：内置模拟器目录与模拟器选择器，支持为平台/游戏配置启动指令并直接拉起游戏。
- 新增云存档：基于 WebDAV 的存档上传、下载与同步，新增云存档页面与相关服务。
- 游戏库支持拼音首字母检索、轮播展示与侧边菜单，游戏编辑改为独立弹窗/页面，新增视频预览与统一 Toast、信息弹窗组件。
- 重构游戏详情与游戏库页面，扩展搜刮选项与资源字段模型；设置项与偏好持久化同步扩充。
- 仓库不再跟踪 APK 产物，`*.apk` 已加入 `.gitignore`；开发者凭据仍仅在构建期注入。

### 0.0.7

- 搜刮新增开发商、发售日期（优先 jp/us）及 wheel、box-texture、box-3D、support-2D、
  fanart、mixrbv 资源，统一以标签名存入 `media/<游戏名>/` 并写入 `savedeck.toml`。
- 视频默认选用 `video-normalized`；搜索结果缺详情时自动补拉 `jeuInfos.php`。
- 手动搜索使用英文译名时，搜刮前弹窗确认是否将译名应用为游戏名，默认不应用。
- 修改排序值后同步调整 `[[games]]` 在 TOML 中的先后位置；搜刮完成提示 1 秒后自动隐藏。
- 移除设置页的开发者凭据选项，`devid` / `devpassword` 仅随构建注入。

### 0.0.6

- 移除源码中硬编码的 ScreenScraper 开发者凭据，改为构建期注入（环境变量
  `SS_DEV_ID` / `SS_DEV_PASSWORD`、`android/local.properties` 或 `--dart-define`）
  或在设置页填写；映射表工具改用环境变量提供凭据。
- 搜刮任务改为后台队列，编辑页内嵌进度条；新增中英翻译，长文本自动分段。
- 更新自适应启动图标与仓库文档。

### 0.0.5

- 新增统一页面切换动画（淡入 + 轻微上移）与淡入缩放的加载指示器，页面切换更连贯。
- 游戏库支持手柄快捷键：A 打开当前平台首个游戏、X 添加 ROM、L/R 切换平台、
  START 打开设置，底部常驻按键提示。
- 设置页适配安全区并统一背景，保存时默认开启 media 媒体目录重命名。
- 更新自适应应用图标。

### 0.0.3

- 重做灰白动态毛玻璃界面；游戏详情页新增视频小窗与分项搜刮选择。
- 手动搜刮改为后台队列，编辑界面内嵌进度条；移除一键搜刮与批量搜刮入口。
- 应用图标改为自适应图标；设置菜单默认折叠，新增视频延时自动播放与保存时重命名 ROM 开关。
- 适配横屏四列网格与手柄/键盘方向键导航；移除底部导航栏，设置入口移至顶部右侧。
- 支持按类型删除 media 资源、保存时同步重命名媒体目录；添加 ROM 时跳过已在平台目录的文件。

### 0.0.2

- 修复 ScreenScraper 侧边/背面图被误当作正面封面的问题，新增翻译功能与平台映射表更新工具。

### 0.0.1

- 首个公开发布版本。
- 游戏库扫描与 `savedeck.toml` 读写、单条与批量 ScreenScraper 搜刮、游戏编辑、
  设置持久化及 Android 所有文件访问授权引导。
