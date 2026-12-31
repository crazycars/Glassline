# Glassline → iPad（iPadOS）移植方案

## Context

Glassline 本身是《Mirror's Edge (iPad, 2010)》到 PC/Android/浏览器的移植：游戏引擎（`src/`，平台无关）+ 可移植层（`port/`，SDL2 + OpenGL ES + OpenAL + FFmpeg），原 iOS 框架（Foundation/UIKit/ObjC runtime/CoreGraphics）全部是**模拟实现**（`port/src/apple/`、`port/src/platform/{objc,uikit,devices}.cpp`）。因此移植回 iPad **不需要动游戏逻辑**，只需要：Apple 工具链交叉编译 + 一个 iOS 平台粘合层（对标 `port/src/platform/android.cpp`）+ 应用外壳打包。

已确认的决策：**GitHub Actions（macOS runner）云构建**（用户无 Mac）→ 产出**未签名 .ipa** → 用户以**免费 Apple ID + Sideloadly/AltStore** 侧载 → 功能**一步到位对齐 Android 版**（多人、编辑器、云存档、皮肤）。CI 跑在用户自己的 **fork** 上。

探索确认的有利条件：
- `tools/port_stubs.py` 已支持 Mach-O（ld64 报错解析、`_` 符号前缀）
- 资源查找无需改动：`SDL_GetBasePath()` 在 iOS 返回 .app 目录 → `branding/`、`config/achievements/` 直接放进 bundle 即命中（`port/src/platform/branding.cpp:11`、`port/src/ea/achievements.cpp:54`、`port/src/text/strings.cpp:282` 已有 `__APPLE__` Resources 探测）
- 数据目录机制（`port/src/apple/files.cpp:377` `dataDir()`，`.ipa` 虚拟 zip 文件系统）设置好 `MEDECOMP_DATA`/`HOME` 环境变量即可原样工作
- 字体：启动器只需 Liberation Sans（照抄 web 的 `tools/web_deps.py:46` 做法），游戏内 8 语言字库来自用户 `.ipa` 本体
- 触摸/手柄/倾斜输入是纯 SDL 事件（`port/src/platform/input.cpp`），iOS 零改动可用；倾斜仅需把 `androidDisplayRotation()` 换成 iOS 版

## 架构总览

```
iPad 上：Glassline.app（单个可执行文件，全静态链接）
  ├─ 游戏引擎 src/（不变） + Apple 模拟层 port/src/apple/（不变）
  ├─ 新增 port/src/platform/ios.mm   ←→  真 UIKit（仅应用外壳：文件选择器/安全区/分享）
  ├─ SDL2(uikit backend, 静态) + OpenAL Soft + FFmpeg + GNS + curl + cairo…（全静态）
  ├─ bundle 资源：branding/ config/ fonts/(Liberation) cacert.pem licenses/
  └─ 数据：Documents/（MEDECOMP_DATA=HOME=Documents，开 Files App 可见 → 可 AirDrop 直接投 .ipa）
CI：fork 仓库 → workflow_dispatch → macos-14 runner → ios/deps.sh（缓存）→ cmake → 打包 .ipa artifact
用户：下载 artifact → Sideloadly 签名安装（7 天重签，或 AltStore 自动续）
```

## A. 工具链与 CMake（新 3 改 2）

1. **新 `port/cmake/ios.cmake`**：`CMAKE_SYSTEM_NAME=Darwin` + `CMAKE_OSX_SYSROOT=iphoneos`（`xcrun --sdk iphoneos --show-sdk-path`）+ `CMAKE_OSX_ARCHITECTURES=arm64` + 部署目标 **iOS 14.0**（文件夹选择器需要）+ `CMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY` + 全局 `add_compile_definitions(MEDECOMP_IOS=1)`。故意**不用** `CMAKE_SYSTEM_NAME=iOS`（那要求 Xcode generator，与仓库的 Makefiles + ExternalProject 流程冲突）。
2. **改 `port/CMakeLists.txt`**：
   - `STUB_SYSTEM_FLAGS` 加 iOS 分支（`port/CMakeLists.txt:88-94` 旁）：`-framework UIKit/Foundation/CoreGraphics/QuartzCore/OpenGLES/AudioToolbox/CoreAudio/AVFoundation/CoreMotion/GameController/Security`，保证 port_stubs 探测链接与实际一致
   - `enable_language(OBJCXX)`，把 `ios.mm` 加入源（glob 只收 `*.cpp`），该文件 `-fobjc-arc`
   - 链接改静态库集合 + `-lc++`；产出普通可执行文件（bundle 组装交给打包脚本，不用 MACOSX_BUNDLE，避开 Xcode generator 依赖）
3. **改 `port/src/audio/ffmpeg.cmake`**：加 iOS 分支——`--target-os=darwin --arch=aarch64 --enable-cross-compile --sdk=iphoneos`，静态链接（照抄 EMSCRIPTEN 的 `--enable-static --disable-shared` 形态 + ANDROID 的 cross 参数形态）；产出 `.a` 并入链接。
4. **改 `port/src/net/gns.cmake`**：新增 `medecomp_gns_ios()`（仿 `medecomp_gns_android`，行 99-140）：OpenSSL `Configure ios64-xcrun`、protobuf/abseil 用 iOS 工具链静态构建、host protoc 在 runner 上原生构建（复用现有 `medecomp_gns_protobuf` 双构建模式）、GNS `BUILD_STATIC_LIB=ON`。
5. **改 `port/include/port/platform.h:9`**：`MEDECOMP_ONE_PROCESS` 条件加 `|| defined(MEDECOMP_IOS)`。

## B. 依赖构建 `ios/deps.sh`（新，镜像 `android/deps.sh`）

同版本同配方，全部**静态库**（iOS 禁止 dlopen 外部库，也避免 Sideloadly 重签嵌套 dylib）：
- 工具链导出：`CC/CXX = clang -arch arm64 -isysroot $SDK -miphoneos-version-min=14.0`，`--host=aarch64-apple-darwin`
- autotools 组：libpng、freetype、expat、fontconfig（`--disable-cache-build`）；meson 组：pixman、cairo；cmake 组：SDL2（`SDL_STATIC=ON` + SDL2main）、OpenAL Soft（CoreAudio backend）、OpenSSL（`ios64-xcrun`）、curl（静态+OpenSSL）、qrencode（静态）
- zlib：用 iOS SDK 自带 `libz.tbd`，写假 `zlib.pc`（照抄 `android/deps.sh` `lib_zlib`）
- 字体：下载 Liberation Sans（版本/sha256 与 `tools/web_deps.py:46` 一致）入 sysroot `share/fonts`
- CA 证书：固定 sha256 下载 `curl.se/ca/cacert.pem` 入 sysroot
- 产出 `build/ios/sysroot/`（pkgconfig 齐全，主构建像 `android/build.sh:34` 一样 `export PKG_CONFIG_LIBDIR` 指过去）；licenses 收集逻辑照抄

## C. 平台粘合层（新 1 个文件 + 守卫清扫）

**新 `port/src/platform/ios.mm`**（ObjC++，对标 android.cpp 全部 8 项服务；C 接口 `extern "C"` 供 platform.h 声明）：
- `iosStartup()`（main.cpp:387 处对应调用）：`MEDECOMP_DATA`/`HOME` = `getenv("HOME") + "/Documents"`（constructor 提前设，仿 `dataDirBeforeMain`；iOS 的 HOME 即沙盒根）、生成 fonts.conf 指 bundle fonts/ + `FONTCONFIG_FILE`、`SSL_CERT_FILE` 指 bundle cacert.pem、SDL hints（`SDL_HINT_ORIENTATIONS="LandscapeLeft LandscapeRight"`、`MOUSE_TOUCH_EVENTS=0`、`ACCELEROMETER_AS_JOYSTICK=0`）、日志重定向到 `Documents/medecomp.log`（仿 `logToLogcat`，iOS stderr 同时进设备 Console）、`chdir(bundle)`、`MEDECOMP_GAME` 发现（复用 `settings::get("game")` + `findGame(dataDir+"/game")` 逻辑，android.cpp:139-153 同款）
- `iosPickFile(dir, kind)`：`UIDocumentPickerViewController`（UTType 按 dialog::Kind 映射：ipa/png/gltf/glevel/文件夹），主线程 present（`dispatch_async(main)` + 工作线程轮询 volatile 结果——与 Android 的 pickFile/轮询 `pickedFile()` 模式一致，file_dialog.cpp:192 的线程框架不动），选中后 security-scoped 拷贝进 `Documents/game|imports`（`.part`+rename，仿 GameActivity.copy）
- `iosPickFolder()`/`iosSyncTextures(bookmarkB64, dir)`：文件夹选择器 + `startAccessingSecurityScopedResource` 遍历拷贝 PNG（逻辑直译 GameActivity.syncTextureFolder，含 `.folder` manifest 与增删同步）；持久化用 **security-scoped bookmark**（base64 存 settings `textures_folder`，对应 Android 的 treeUri）
- `iosWindowInsets(l,t,r,b)`：key window `safeAreaInsets` × scale（对应 `androidWindowInsets`）；`iosDensity()`：`UIScreen.scale`；`iosDisplayRotation()`：`UIInterfaceOrientation`→0..3（供 input.cpp:892 accelTilt 用）
- `iosShareFile(path, name)`：`UIActivityViewController`（替换 `androidSaveToDownloads` 的 4 个调用点）
- `appRestart()`：**进程内重启**——把 main.cpp 的主流程在 `MEDECOMP_IOS` 下包成 `do { … } while (takeRestartRequest())` 循环（对应 web.cpp:83 的 JS 重入方案），重启 = `destroyWindow()`（present.cpp:1303）+ 状态复位 + 回到 launcher

**`__ANDROID__` 守卫清扫**（65 处，规则统一：`#if defined(__ANDROID__) || defined(MEDECOMP_IOS)` 表示"移动端行为"；JNI 专属处留 Android、加 iOS 分支）：
- `launcher.cpp`（25 处）：密度缩放、insets 内边距、触屏布局/页脚、纹理文件夹 UI、exportLevel（1670：改走 iosShareFile）、"display available" 列表
- `present.cpp`（7 处）：强制无边框（485）、竖屏宽高交换（906）、生命周期 watch 加 iOS 分支（`SDL_APP_WILLENTERBACKGROUND` → `surfaceDestroying()`，GLES 后台渲染禁令）；跳过 778-787 的 ANGLE Frameworks 探测（macOS 专属）
- `strings.cpp`（6 处触屏提示文案）、`editor.cpp`（5 处触摸/turn 集成）、`heroine_tab.cpp`（4 处导入导出→picker/分享）、`main.cpp`（4 处：崩溃处理器排除、`SDL_GetPreferredLocales` 系统语言）、`input.cpp`（accelTilt 旋转源）、`touch_device.h`（默认触摸 UI=true）、`prelude.h:43`（禁 SPLIT_STACKED）、`update.cpp:331`（无自更新）、`gfx/uiimage.cpp:123`（壁纸保存→Documents/Pictures+分享）、`gfx/shadows.cpp:73`（GLES precision）、`skin_preview.cpp:215`（皮肤导出）
- `file_dialog.cpp:217`：加 `MEDECOMP_IOS` 分支（Ipa/Png/Gltf/LevelFile→iosPickFile；MusicFolder→创建 `Documents/music`，与 Android 同款"用户用文件管理器投放"）
- `process.cpp`：iOS 分支补 `spawn/poll` 空实现（仿 115-118 Android），`selfPath` 已有 `__APPLE__` 版（98-104）
- `turn.cpp`：不需要 iOS 分支（Info.plist 锁横屏 + `UIRequiresFullScreen` 后 `quarter()` 恒 0，走桌面路径）

## D. 静态链接改造（iOS 禁 dlopen，4 处）

- `port/src/ea/http.cpp:104-137`：curl 的 dlopen+dlsym 表 → `MEDECOMP_IOS` 下直接取 `&curl_*` 符号填表（表结构不动）
- `port/src/ea/account.cpp:38-42,221`：qrencode 同上
- `port/src/net/net.cpp:147-190`：GNS 同上（直连静态符号，跳过 `<exedir>/lib` 探测）
- `port/src/audio/openal.cpp:88,141`：`dlsym(RTLD_NEXT)` interposer → iOS 下 HOOK 表直连静态 OpenAL 真实符号

## E. 应用外壳与打包（新 `ios/` 目录 + 打包脚本）

- **新 `ios/Info.plist.in`**：`CFBundleIdentifier=space.mooncellar.rooftops`（对齐 Android namespace）、横屏锁定、`UIRequiresFullScreen=YES`、`UIFileSharingEnabled=YES` + `LSSupportsOpeningDocumentsInPlace=YES`（Files App 可见 Documents → 可直接 AirDrop 投放 .ipa，与 `findGame` 扫描 `Documents/game` 天然衔接）、`NSLocalNetworkUsageDescription`（GNS 局域网发现弹窗）、`CFBundleDocumentTypes`（.ipa/.glevel "用其他应用打开"入口）、`ITSAppUsesNonExemptEncryption=NO`、`MinimumOSVersion=14.0`、iPhone+iPad 通用
- **新 `ios/LaunchScreen.storyboard`**（纯色+logo，runner 上用 `ibtool` 编译为 .storyboardc）
- **新 `ios/AppIcon.appiconset/`**：由 `port/branding/app-icon-512.png` 用 sips/ImageMagick 生成全套尺寸，runner 上 `actool` 编译 Assets.car
- **新 `tools/ios_dist.py`**（仿 `tools/win_dist.py`/`mac_dist.py` 定位）：组装 `Payload/Glassline.app/`{可执行文件、Info.plist（版本号注入）、LaunchScreen.storyboardc、Assets.car、branding/、config/achievements+两个 tsv、fonts/、cacert.pem、licenses/（deps+GNS+FFmpeg 全部许可文本）} → zip 为 `glassline-ios-arm64-<版本>-unsigned.ipa`；同时输出 `port-status.json` 供符号审计
- **改 `build.sh`**：加 `ios)` case（仅 macOS 可跑：deps → cmake(ios.cmake) → 构建 → ios_dist.py；`check_tools` 加 ios 行）；`.gitignore`/`run.sh` 不动（安装走 Sideloadly，无本地 run 目标）

## F. CI（新 `.github/workflows/ios.yml`）

- 触发：`workflow_dispatch`（日常）+ `v*` tag（随版本）；`runs-on: macos-14`（arm64 原生，公开 fork 免费）
- 步骤：checkout → `brew install meson ninja pkg-config autoconf automake libtool` → **actions/cache**（key=hash(`ios/deps.sh`) → `build/ios/sysroot`；key=hash(gns.cmake,ffmpeg.cmake,deps) → ExternalProject 目录）→ `./build.sh ios` → 上传 `.ipa` + `port-status.json` artifacts
- 首跑约 40-70 分钟（deps+protobuf/abseil/GNS+FFmpeg），缓存后 10-15 分钟
- 现有 release.yml 不动（不向上游发布）；fork 上 Actions 需用户手动启用

## G. 文档

- 新 `docs/ios.md`（英文，随仓库语言）：构建、Sideloadly/AltStore 安装步骤、7 天重签说明、Files App 投 .ipa 技巧、已知限制
- README「Known limitations / How to play」加 iOS 侧载一小节

## 风险与对策

| 风险 | 对策 |
|---|---|
| GNS/protobuf iOS 交叉编译未知坑（Android 当年打了 2 个补丁，gns.cmake:127） | deps+GNS 作为 CI 第一阶段单独跑通，早失败早迭代 |
| 模拟层 `objc_msgSend`/`CFRetain` 等 extern "C" 符号与真系统框架共存 | dyld 两级命名空间下可执行文件内定义优先、系统库内部绑定不受影响；port_stubs 探测链接会提前暴露冲突，兜底方案是 iOS 下给 shim 符号加前缀 |
| 无 iPad 端自动测试，只能靠用户实机验证 | CI 门禁：链接零未定义（stubs 中 gl/cg/cf/objc/uikit/platform 组缺失数必须 ≤ Android 基线）；`port-status.json` 上传为 artifact 人工比对 |
| Windows 本地无法编译 ObjC++/iOS | 共享 C++ 改动尽量先在 fork 的 linux CI job 验证不破坏现有平台；小步提交、每步 CI 绿 |
| 免费签名 7 天过期 | 文档写明 AltStore 自动续期方案 |

## 验证（端到端）

1. **CI**：`workflow_dispatch` 全绿，产出 `glassline-ios-*-unsigned.ipa`；`port-status.json` 与 Android 构建对比无新增缺失符号组
2. **用户实机**（Sideloadly 安装后逐项过）：启动器出现 → Browse 选 .ipa（或 Files App 投放 `Documents/game/`）→ 校验变绿 → Play → 屋顶关卡：滑动跑跳/双指转向/倾斜平衡/暂停 → 成就弹出 → 音乐播放 → 重启后设置保留 → 关卡编辑器创建+Test → 多人：CREATE GAME 与 PC 版互通 → 云存档扫码登录 → 导出 .glevel 走分享面板 → 皮肤模板导出
3. **回归**：fork 上 linux/windows/android/web 四个现有 job 保持绿（守卫全部为增量式 `||` 条件，不改现有平台行为）

## 明确不做（与 Android 版对齐的既有裁剪）

HD 纹理生成（需 Vulkan，PC-only）、自更新（同 Android）、开场视频播放（现有 uikit.cpp 即为占位，全平台一致）、App Store 上架/付费签名、模拟器 target（可后续追加）。

## 实施顺序

1. 分支 `ios-port`；A（工具链/CMake）+ B（deps.sh）+ F（CI 骨架，先只跑到 deps 缓存成功）
2. C（ios.mm + platform.h + main.cpp 重启循环）→ CI 编译链接打通（stubs 审计）
3. D（静态链接 4 处）+ ffmpeg/gns iOS 分支 → 链接完整可执行文件
4. E（外壳打包出 .ipa）→ 用户首次实机侧载冒烟
5. C 的守卫清扫逐模块补全功能（launcher/present/editor/export/multiplayer）→ 实机全功能清单
6. G 文档 + 收尾