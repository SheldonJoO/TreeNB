#!/bin/bash
# TreeNB 无签名 IPA 组装：把 xcarchive 转成可侧载的 IPA 结构
# 单包无跳转方案：openSSS Shell 是主界面，LC 引擎以 framework 内嵌，
#   TreeWidget 作为 appex 内嵌，不再有 openSSS 作为 guest 的 dylibify/包装步骤。
set -euo pipefail

cd "$(dirname "$0")/.."
ARCHIVE_PATH="${ARCHIVE_PATH:-build/TreeNB.xcarchive}"
SCHEME="${SCHEME:-TreeNB}"

echo "==> [1/4] 解出 archive 的 Payload"
rm -rf build/Payload
cp -a "$ARCHIVE_PATH/Products/Applications" build/Payload

APP=$(find build/Payload -maxdepth 1 -name "*.app" -type d | head -1)
[ -n "$APP" ] || { echo "找不到 .app" >&2; exit 1; }
echo "  app=$APP"

echo "==> [1.5/4] 校验 Info.plist 关键键（防 xcodegen properties 覆盖回归）"
BGMODES=$(/usr/libexec/PlistBuddy -c "Print :UIBackgroundModes" "$APP/Info.plist" 2>/dev/null || true)
if ! echo "$BGMODES" | grep -q "location"; then
  echo "致命错误: UIBackgroundModes 缺少 location！上游启动代码调用 setAllowsBackgroundLocationUpdates:，缺此声明会导致 CoreLocation 启动断言秒退。" >&2
  echo "当前 UIBackgroundModes: $BGMODES" >&2
  echo "请在 project.yml 的 info.properties.UIBackgroundModes 补回 location 后重新构建。" >&2
  exit 1
fi
echo "  UIBackgroundModes 含 location，校验通过"

# 虚拟定位真修复校验：IDevice 必须是带 location_simulation 的自编译产物，
# 且不得编入旧的 C 假桩（否则 duplicate symbol 或定位仍是假的）。
IDEF_LIB="upstream/openSSS/local/idevice/swift/IDevice.xcframework/ios-arm64/libidevice_ffi.a"
if [ ! -f "$IDEF_LIB" ]; then
  echo "致命错误: 缺少自编译 IDevice 产物 ${IDEF_LIB}，虚拟定位会失效。" >&2
  echo "请确认 CI/本地已跑 scripts/build_idevice.sh。" >&2
  exit 1
fi
for locsym in location_simulation_new location_simulation_set location_simulation_clear location_simulation_free pairable_host_prepare_with_file; do
  if [ "$(nm -gU "$IDEF_LIB" 2>/dev/null | grep -c "_${locsym}$")" -eq 0 ]; then
    echo "致命错误: 自编译 IDevice 缺必需符号 _${locsym}，定位或 RemoteRP 持久身份不会生效。" >&2
    exit 1
  fi
done
if [ -f "upstream/openSSS/AltStore/TreeNB/location_simulation_stubs.c" ]; then
  echo "致命错误: 定位假桩 location_simulation_stubs.c 被编入，与真符号冲突。" >&2
  exit 1
fi
echo "  虚拟定位与 RemoteRP 持久身份校验通过（自编译符号齐全 + 无假桩）"

# IPA 文档类型：UIDocumentPicker 按 com.apple.itunes.ipa 过滤，缺声明则选不了 .ipa 文件。
IPA_DECL=$(/usr/libexec/PlistBuddy -c "Print :UTImportedTypeDeclarations" "$APP/Info.plist" 2>/dev/null || true)
if ! echo "$IPA_DECL" | grep -q "com.apple.itunes.ipa"; then
  echo "致命错误: UTImportedTypeDeclarations 缺少 com.apple.itunes.ipa！容器页 UIDocumentPicker 按此 UTI 过滤，缺声明将无法选择 .ipa 文件。" >&2
  echo "请在 project.yml 的 info.properties 补回 UTImportedTypeDeclarations / CFBundleDocumentTypes 的 IPA 声明后重新构建。" >&2
  exit 1
fi
echo "  UTImportedTypeDeclarations 含 com.apple.itunes.ipa，校验通过"

STORYBOARD=$(/usr/libexec/PlistBuddy -c "Print :UIApplicationSceneManifest:UISceneConfigurations:UIWindowSceneSessionRoleApplication:0:UISceneStoryboardFile" "$APP/Info.plist" 2>/dev/null || true)
if [ "$STORYBOARD" != "Main" ]; then
  echo "致命错误: SceneManifest 缺少 UISceneStoryboardFile=Main！openSSS 的 SceneDelegate 不手动创建 window/root，靠 Main.storyboard 自动交接；缺此键启动后全黑屏。" >&2
  echo "当前 UISceneStoryboardFile: '${STORYBOARD}'" >&2
  echo "请在 project.yml 的 info.properties.UIApplicationSceneManifest 补回 UISceneStoryboardFile: Main 后重新构建。" >&2
  exit 1
fi
echo "  SceneManifest 含 UISceneStoryboardFile=Main，校验通过"

DELEGATE=$(/usr/libexec/PlistBuddy -c "Print :UIApplicationSceneManifest:UISceneConfigurations:UIWindowSceneSessionRoleApplication:0:UISceneDelegateClassName" "$APP/Info.plist" 2>/dev/null || true)
DELEGATE="${DELEGATE:-}"
case "${DELEGATE}" in
  *.SceneDelegate)
    printf '  UISceneDelegateClassName=%s, check passed\n' "$DELEGATE"
    ;;
  *)
    printf 'FATAL: UISceneDelegateClassName=[%s] is empty or has no module prefix. Swift class real name is <Module>.SceneDelegate (this app: TreeNB.SceneDelegate). A bare name makes system fail to load scene delegate -> no root window -> black screen.\n' "$DELEGATE" >&2
    printf 'Fix: in project.yml set UISceneDelegateClassName with PRODUCT_MODULE_NAME prefix, then rebuild.\n' >&2
    exit 1
    ;;
esac

echo "==> [1.6/4] 校验 IPA 导入链路不是桩实现"
ENGINE_SRC="Sources/Bridge/LCEngineEntry.m"
if grep -q 'TODO(upstream): 调用 LCMachOUtils.unzipIPA' "$ENGINE_SRC"; then
  echo "致命错误: LCEngineEntry.m 的 installIPA 仍是 TODO 桩（只建临时目录不解压），导入 IPA 会静默失败。" >&2
  exit 1
fi
if ! grep -q 'TNBExtractIPAAtPath' "$ENGINE_SRC"; then
  echo "致命错误: LCEngineEntry.m 缺少真实解压实现 TNBExtractIPAAtPath。" >&2
  exit 1
fi
LC_FW_BIN=$(find "$APP/Frameworks" -maxdepth 2 -type f -name LiveContainerShared 2>/dev/null | head -1 || true)
if [ -n "$LC_FW_BIN" ] && ! otool -L "$LC_FW_BIN" | grep -q 'libarchive'; then
  echo "致命错误: LiveContainerShared 未链接 libarchive，IPA 解压会链接失败。" >&2
  exit 1
fi
echo "  IPA 导入链路校验通过（真实解压 + libarchive 已链接）"

echo "==> [1.7/4] 校验容器 bootstrap 不存在 nil 数组崩溃点"
if grep -q '@\[self.bundleRoot, self.groupBundleRoot\]' "$ENGINE_SRC"; then
  echo "致命错误: bootstrapWithError 用数组字面量装 groupBundleRoot，重签后 App Group 为 nil 会瞬间闪退。" >&2
  exit 1
fi
if ! grep -q 'effectiveGroupRoot = groupRoot ?: docs' "$ENGINE_SRC"; then
  echo "致命错误: bootstrapWithError 缺少 App Group nil fallback。" >&2
  exit 1
fi
echo "  bootstrap nil 防护校验通过"

echo "==> [1.8/4] 校验 guest 冷启动接管链路"
if ! grep -q 'takeOverIfGuestPending' "$ENGINE_SRC"; then
  echo "致命错误: LCEngineEntry.m 缺少冷启动接管钩子实现。" >&2
  exit 1
fi
# ★ 入口位置硬校验（2026-11-24 真机 .ips 根因）：接管必须在进程 main.swift 里、
#   宿主 UIApplicationMain 之前。若被放回 didFinishLaunchingWithOptions，
#   UIApplication 单例已存在，guest 再起 UIApplicationMain 会断言
#   "Dispatch queue already set" 闪退。同时 AppDelegate 必须移除 @UIApplicationMain
#   否则与 main.swift 顶层入口重复编译。
MAIN_ENTRY="upstream/openSSS/AltStore/main.swift"
if [ ! -f "$MAIN_ENTRY" ]; then
  echo "致命错误: 缺少 $MAIN_ENTRY —— guest 接管没有前移到进程入口。" >&2
  exit 1
fi
if ! grep -q 'takeOverIfGuestPending' "$MAIN_ENTRY"; then
  echo "致命错误: main.swift 未调用 takeOverIfGuestPending，guest 冷启动不会接管。" >&2
  exit 1
fi
# ★ Widget 直达精确启动 + 零闪屏（2026-11-24）：main.swift 必须在
#   UIApplicationMain 之前消费小组件 pending launch，否则点组件仍会进上次残留的
#   guest 且先闪一下 openSSS。
if ! grep -q 'consumePendingLaunch' "$MAIN_ENTRY"; then
  echo "致命错误: main.swift 未消费小组件 pending launch，点组件会进错 App 且闪屏。" >&2
  exit 1
fi
WIDGET_BRIDGE="upstream/openSSS/AltStore/TreeNB/Container/TreeWidgetBridge.swift"
if ! grep -q 'func consumePendingLaunch' "$WIDGET_BRIDGE" 2>/dev/null; then
  echo "致命错误: TreeWidgetBridge 缺少 consumePendingLaunch，widget pending 通道不成立。" >&2
  exit 1
fi
WIDGET_VIEW="upstream/openSSS/AltWidget/TreeNB/TreeLaunchWidget.swift"
if [ ! -f "$WIDGET_VIEW" ] || ! grep -q 'app.launchURL' "$WIDGET_VIEW" || ! grep -q 'Link(destination: url)' "$WIDGET_VIEW"; then
  echo "致命错误: TreeLaunchWidget 缺少 Link 深链入口，小组件无法直达 guest。" >&2
  exit 1
fi
if grep -q '^@UIApplicationMain' upstream/openSSS/AltStore/AppDelegate.swift 2>/dev/null; then
  echo "致命错误: AppDelegate.swift 仍带 @UIApplicationMain，与 main.swift 重复入口（编译失败）。" >&2
  exit 1
fi
if grep -q 'LCEngineEntry.takeOverIfGuestPending' upstream/openSSS/AltStore/AppDelegate.swift 2>/dev/null; then
  echo "致命错误: AppDelegate 里仍有热接管调用（didFinishLaunching 太晚，会二次 UIApplicationMain 闪退）。" >&2
  exit 1
fi
echo "  入口前移校验通过（main.swift 唯一入口，AppDelegate 无 @UIApplicationMain）"
if ! grep -q 'setObject:bundleName forKey:@"selected"' "$ENGINE_SRC"; then
  echo "致命错误: launchGuestApp 未写入正确的 selected 键（写成 selectedApp 会导致 guest 永不启动）。" >&2
  exit 1
fi
# ★ 小组件深链接入硬校验（2026-11-24 真机 bug）：TNBDeepLinkRouter 必须在
#   SceneDelegate 冷/热两处 URL 入口被调用，否则点小组件只进 openSSS 界面。
ROUTER_SRC="upstream/openSSS/AltStore/TreeNB/Routing/TNBDeepLinkRouter.swift"
SCENE_SRC="upstream/openSSS/AltStore/SceneDelegate.swift"
if [ -f "$ROUTER_SRC" ] && ! grep -q 'launchGuestApp' "$ROUTER_SRC"; then
  echo "致命错误: TNBDeepLinkRouter 未直接调用 launchGuestApp，冷启动时通知会丢失。" >&2
  exit 1
fi
if [ -f "$SCENE_SRC" ]; then
  route_cnt=$(grep -c 'TNBDeepLinkRouter.shared.handle' "$SCENE_SRC" || true)
  if [ "$route_cnt" -lt 2 ]; then
    echo "致命错误: SceneDelegate 深链路由注入不足（$route_cnt 处，期望冷/热共>=2），点小组件不会启动 guest。" >&2
    exit 1
  fi
  echo "  小组件深链路由校验通过（SceneDelegate 冷/热共 $route_cnt 处接入）"
fi
if ! grep -q 'launchToGuestAppWithClassicMode' "$ENGINE_SRC"; then
  echo "致命错误: launchGuestApp 未委托 LCSharedUtils 重启进程，热调 LiveContainerMain 会闪退。" >&2
  exit 1
fi
# ★ 卸载真删校验（2026-11-24）：容器 App 删除后必须真删磁盘目录，
#   否则 installedGuestBundleNames 下次扫描把它捞回来（"删了又出现"）。
if ! grep -q 'uninstallGuest' "$ENGINE_SRC"; then
  echo "致命错误: LCEngineEntry.m 缺少 uninstallGuest 真删实现，删除会复现。" >&2
  exit 1
fi
ROOT_VIEW="upstream/openSSS/AltStore/TreeNB/Container/ContainerRootView.swift"
if [ -f "$ROOT_VIEW" ]; then
  if ! grep -q 'model.uninstall' "$ROOT_VIEW"; then
    echo "致命错误: ContainerRootView 删除未接引擎卸载，只是 UI 假删除。" >&2
    exit 1
  fi
  if ! grep -q 'layoutMode' "$ROOT_VIEW"; then
    echo "致命错误: ContainerRootView 缺少宫格/列表切换实现。" >&2
    exit 1
  fi
  echo "  卸载真删 + 宫格/列表切换校验通过"
fi
# ★ 本轮（2026-11-24 晚）硬校验：
# 1) 冷启动新鲜度门：防止 widget 深链冷启误用残留 selected 进旧 App。
if ! grep -q 'TNBGuestLaunchIntentTS' "$ENGINE_SRC"; then
  echo "致命错误: 引擎缺少 TNBGuestLaunchIntentTS 新鲜度门，点小组件会进上次残留的 App。" >&2
  exit 1
fi
# 2) 容器页显示名来自 guest Info.plist 的元数据快照，不再在视图层逐项读取。
if ! grep -q 'CFBundleDisplayName' "$ENGINE_SRC" || \
   ! grep -q '@"displayName": displayName' "$ENGINE_SRC" || \
   ! grep -q 'model.visibleGuestApps' "$ROOT_VIEW" || \
   ! grep -q 'Text(app.displayName)' "$ROOT_VIEW"; then
  echo "致命错误: guest 中文显示名的元数据读取或列表绑定缺失，容器 App 名称会回退到英文 bundle id。" >&2
  exit 1
fi
# 3) widget 点击回退 Link 深链（App Intent 在侧载 widget 上点击无响应）。
WIDGET_VIEW="upstream/openSSS/AltWidget/TreeNB/TreeLaunchWidget.swift"
if [ -f "$WIDGET_VIEW" ] && ! grep -q 'Link(destination:' "$WIDGET_VIEW"; then
  echo "致命错误: TreeLaunchWidget 未用 Link 深链，点小组件会无响应。" >&2
  exit 1
fi
# 4) Anisette 默认值：本机 Anisette 默认关闭。
UDALT_SRC="upstream/openSSS/AltStore/Core/Extensions/UserDefaults+AltStore.swift"
if [ -f "$UDALT_SRC" ] && grep -q '#keyPath(UserDefaults.useOnDeviceAnisette): true' "$UDALT_SRC"; then
  echo "致命错误: 本机 Anisette 默认仍为 true，应默认关闭。" >&2
  exit 1
fi
# 5) 屏蔽 iOS 更新入口已注入设置页。
SETTINGS_SRC="upstream/openSSS/AltStore/Settings/SettingsViewController.swift"
if [ -f "$SETTINGS_SRC" ] && ! grep -q 'TNBOSUpdateBlockerView' "$SETTINGS_SRC"; then
  echo "致命错误: 设置页未注入屏蔽 iOS 更新入口。" >&2
  exit 1
fi
echo "  新鲜度门 + 中文名 + Link 深链 + Anisette 默认值 + 屏蔽更新入口校验通过"

# ★ 本轮（2026-11-24 深夜）硬校验：
# A) widget 深链 host 必须是 livecontainer-launch（guest 前台切换才不被 hook 吞）。
TWB="upstream/openSSS/AltWidget/TreeNB/TreeWidgetBridge.swift"
if [ -f "$TWB" ] && ! grep -q 'openssai://livecontainer-launch' "$TWB"; then
  echo "致命错误: widget 深链 host 不是 livecontainer-launch，guest 前台点组件无反应。" >&2
  exit 1
fi
# B) 上游 URL 启动路径补写新鲜度标记（guest 前台切换重启后能被冷启接管）。
LCUTIL="upstream/TreeNewBee/LiveContainer/LCSharedUtils.m"
if [ -f "$LCUTIL" ] && ! grep -q 'TNBGuestLaunchIntentTS' "$LCUTIL"; then
  echo "致命错误: launchToGuestAppWithURL 未补 TNBGuestLaunchIntentTS，guest 前台切换会退回宿主。" >&2
  exit 1
fi
# C) 免确认开关（点组件直接切换，不弹确认框）。
if ! grep -q 'LCSwitchAppWithoutAsking' "$ENGINE_SRC"; then
  echo "致命错误: 未设置 LCSwitchAppWithoutAsking，guest 前台切换会弹确认框。" >&2
  exit 1
fi
# D) 「我的」Tab 管理区屏蔽更新入口（用户真正能找到的位置）。
PROFILE_SRC="upstream/openSSS/AltStore/Shell/ProfileViewController.swift"
if [ -f "$PROFILE_SRC" ] && ! grep -q 'case appearance, storage, osUpdateBlock' "$PROFILE_SRC"; then
  echo "致命错误: 管理区未加入屏蔽 iOS 更新入口。" >&2
  exit 1
fi
# E) 关于页品牌归一。
ABOUT_SRC="upstream/openSSS/AltStore/Shell/AboutViewController.swift"
if [ -f "$ABOUT_SRC" ] && ! grep -q 'TreeNewBee Ⅱ' "$ABOUT_SRC"; then
  echo "致命错误: 关于页未改成 TreeNewBee Ⅱ。" >&2
  exit 1
fi
# F) 容器页标题去重（VC 不得再设 title="容器"）。
CTVC="upstream/openSSS/AltStore/TreeNB/Container/ContainerTabViewController.swift"
if [ -f "$CTVC" ] && grep -q 'title = "容器"' "$CTVC"; then
  echo "致命错误: 容器页 VC 仍设 title=容器，顶部会出现两个标题。" >&2
  exit 1
fi
# G) 顶部空白修复：外层 containerNav 必须隐藏导航栏，只留 SwiftUI 那层，
# 否则状态栏下方多出 44pt 空 bar，标题看着"没回到顶部"。
if [ -f "$CTVC" ] && ! grep -q 'setNavigationBarHidden(true' "$CTVC"; then
  echo "致命错误: 容器页未隐藏外层空导航栏，顶部会出现黑空白。" >&2
  exit 1
fi
echo "  widget livecontainer-launch + URL 新鲜度 + 免确认 + 管理区入口 + 品牌归一 + 标题去重 + 顶部空栏隐藏校验通过"

# ★ 本轮（2026-11-25 细节打磨）硬校验：
# 1) App 图标：上游 appiconset 必须已被图6覆盖（1024.png 存在 = 铺图标成功）。
ICON_1024="upstream/openSSS/AltStore/Resources/Icons.xcassets/AppIcon.appiconset/1024.png"
if [ ! -f "$ICON_1024" ]; then
  echo "致命错误: 缺少 App 图标 1024.png，A0 铺图标未执行。" >&2
  exit 1
fi
if [ "$(find upstream/openSSS/AltStore/Resources/Icons.xcassets/AppIcon.appiconset -name '*.png' | wc -l | tr -d ' ')" -lt 18 ]; then
  echo "致命错误: App 图标尺寸不全（<18 个 png），A0 铺图标不完整。" >&2
  exit 1
fi
# 2) Tab 顺序：树应用第一 / 侧载第三，应用页 Tab 改名，guest 退出回落观察器。
SHELL_SRC="upstream/openSSS/AltStore/Shell/ShellTabBarController.swift"
if [ -f "$SHELL_SRC" ]; then
  grep -q 'viewControllers = \[containerNav, locationNavigationController, appsNavigationController, profileNavigationController\]' "$SHELL_SRC" \
    || { echo "致命错误: Tab 顺序不是树应用第一。" >&2; exit 1; }
  grep -q 'title: "树🌲侧载"' "$SHELL_SRC" \
    || { echo "致命错误: 应用 Tab 未改名树🌲侧载。" >&2; exit 1; }
  grep -q 'title: "树🌲应用"' "$SHELL_SRC" \
    || { echo "致命错误: 容器 Tab 未改名树🌲应用。" >&2; exit 1; }
  grep -q 'tnbGuestDidExit' "$SHELL_SRC" \
    || { echo "致命错误: guest 退出回落树应用 Tab 观察器缺失。" >&2; exit 1; }
fi
# 3) 品牌：应用页 / 支持入口 → TreeNB Ⅱ。
APPS_SRC="upstream/openSSS/AltStore/Shell/AppsViewController.swift"
if [ -f "$APPS_SRC" ] && ! grep -q 'navigationItem.title = "🌲TreeNB Ⅱ"' "$APPS_SRC"; then
  echo "致命错误: 应用页大标题未改成 TreeNB Ⅱ。" >&2
  exit 1
fi
if [ -f "$PROFILE_SRC" ] && ! grep -q 'title: "支持与动力"' "$PROFILE_SRC"; then
  echo "致命错误: 支持入口未改成支持与动力。" >&2
  exit 1
fi
# 4) 容器页：标题 inline（回顶部）+ 小组件仍用星标 + 顶栏只留左侧单图标。
# B1r 起星标/魔法棒/钥匙/安装都收进右侧 ellipsis.circle 二级菜单，
# 所以这里既接受旧的 Image(...) 也接受新的 Label(..., systemImage:)。
if [ -f "$ROOT_VIEW" ]; then
  grep -q 'navigationBarTitleDisplayMode(.inline)' "$ROOT_VIEW" \
    || { echo "致命错误: TreeApps 标题未设 inline，会落在半中位置。" >&2; exit 1; }
  if ! grep -q 'Image(systemName: "star.fill")' "$ROOT_VIEW" \
     && ! grep -q 'systemImage: "star.fill"' "$ROOT_VIEW"; then
    echo "致命错误: 小组件设置图标未改成星标（与布局切换太像）。" >&2
    exit 1
  fi
  grep -q 'ellipsis.circle' "$ROOT_VIEW" \
    || { echo "致命错误: 顶栏二级菜单（ellipsis.circle）丢失。" >&2; exit 1; }
fi
# 5) Widget 图标放大到接近原生主屏（>=58pt），不再用 42pt 小图标。
if [ -f "$WIDGET_VIEW" ] && ! grep -q 'iconSize: 60' "$WIDGET_VIEW"; then
  echo "致命错误: widget 图标未放大（缺 iconSize: 60）。" >&2
  exit 1
fi
# 6) IDevice 自编译库已 strip -S（体积优化，符号仍全）。
IDEF_LIB_LOCAL="upstream/openSSS/local/idevice/swift/IDevice.xcframework/ios-arm64/libidevice_ffi.a"
if [ -f "$IDEF_LIB_LOCAL" ]; then
  echo "  IDevice 静态库体积: $(stat -f%z "$IDEF_LIB_LOCAL") bytes（strip 后应 ≈13.8MB）"
fi
echo "  图标 + Tab 顺序/命名 + 退出回落 + 品牌 + 标题 inline + 星标图标 + widget 大图标校验通过"

if ! grep -q 'ensureHostLaunchOverrides' "$ENGINE_SRC"; then
  echo "致命错误: 缺少宿主 URL scheme / App Group 覆盖注入，重签后 lcAppUrlScheme/lcAppGroupPath 会拿错导致 guest 闪退。" >&2
  exit 1
fi
if ! grep -q 'TNBHostUrlScheme' "$ENGINE_SRC"; then
  echo "致命错误: 未写入 TNBHostUrlScheme 覆盖键。" >&2
  exit 1
fi
if ! grep -q 'TNBHostAppGroupPath' "$ENGINE_SRC"; then
  echo "致命错误: 未写入 TNBHostAppGroupPath 覆盖键。" >&2
  exit 1
fi
# 上游 LCBootstrap 必须已被 patch 成优先读这两个覆盖键，否则写了也没用。
LC_BOOTSTRAP="upstream/TreeNewBee/LiveContainer/LCBootstrap.m"
if [ -f "$LC_BOOTSTRAP" ]; then
  if ! grep -q 'TNBHostUrlScheme' "$LC_BOOTSTRAP" || ! grep -q 'TNBHostAppGroupPath' "$LC_BOOTSTRAP"; then
    echo "致命错误: 上游 LCBootstrap.m 未注入宿主覆盖读取分支，guest 冷启动仍会拿错 scheme/appGroup。" >&2
    echo "请确认 patch_upstream.sh 的 A4c 段已执行。" >&2
    exit 1
  fi
fi
LC_SHARED="upstream/TreeNewBee/LiveContainer/LCSharedUtils.m"
if [ -f "$LC_SHARED" ]; then
  if ! grep -q 'TREENB_MAINBUNDLE_FIX' "$LC_SHARED"; then
    echo "致命错误: LCSharedUtils.m 缺少 mainBundle nil 兜底，宿主冷启动重启会 initWithContentsOfFile:nil 抛异常。" >&2
    echo "请确认 patch_upstream.sh 的 A4d 段已执行。" >&2
    exit 1
  fi
fi
# A4e：上游 LCBootstrap 必须自己会创建 tweakFolder 并修好断链，否则宿主侧
# 万一没跑到，guest 依旧报 TweakLoader.dylib no such file。
if [ -f "$LC_BOOTSTRAP" ]; then
  if ! grep -q 'TREENB_TWEAKS_FIX' "$LC_BOOTSTRAP"; then
    echo "致命错误: 上游 LCBootstrap.m 未注入 Tweaks 目录/软链自愈，guest dlopen TweakLoader.dylib 仍会失败。" >&2
    echo "请确认 patch_upstream.sh 的 A4e 段已执行。" >&2
    exit 1
  fi
fi
if ! grep -q 'ensureTweakLoaderSymlink' "$ENGINE_SRC"; then
  echo "致命错误: 宿主缺少 TweakLoader symlink 前置条件保障。" >&2
  exit 1
fi
if ! grep -q 'autoImportBundledCertificateIfNeeded' "$ENGINE_SRC"; then
  echo "致命错误: 宿主缺少内置 p12 证书自动导入。" >&2
  exit 1
fi
echo "  guest 冷启动接管链路校验通过（含宿主 scheme/appGroup 覆盖 + Tweaks 自愈 + 证书自动导入）"

echo "==> [1.9/4] 校验小组件快照写入链路"
if ! grep -rq 'TNBWidgetSnapshotWriter' Sources/Container/WidgetSettings.swift 2>/dev/null; then
  echo "致命错误: 缺少小组件快照写入器，小组件会永远显示空。" >&2
  exit 1
fi
if ! grep -q 'WidgetKit.framework' project.yml; then
  echo "致命错误: 主 App 缺少 WidgetKit.framework 依赖，WidgetCenter 刷新会链接失败。" >&2
  exit 1
fi
echo "  小组件快照写入链路校验通过"

echo "==> [1.10/4] 校验 JIT-less 签名链路"
# 先归位：xcodegen 对 dylib 的 `embed: true` 走 Copy Bundle Resources，产物落在 App
# 根目录；而 LCUtils 运行时 dlopen 的是 @executable_path/Frameworks/ZSign.dylib。
# 把根目录的 ZSign.dylib 移到 Frameworks/，两者路径对齐后再校验。
if [ -f "$APP/ZSign.dylib" ]; then
  mkdir -p "$APP/Frameworks"
  mv -f "$APP/ZSign.dylib" "$APP/Frameworks/ZSign.dylib"
  echo "  已移动 ZSign.dylib → Frameworks/"
elif [ ! -f "$APP/Frameworks/ZSign.dylib" ]; then
  ZS_SRC=$(find "$ARCHIVE_PATH" -name 'ZSign.dylib' -type f 2>/dev/null | head -1)
  if [ -n "$ZS_SRC" ]; then
    mkdir -p "$APP/Frameworks"
    cp -f "$ZS_SRC" "$APP/Frameworks/ZSign.dylib"
    echo "  已从 archive 补拷 ZSign.dylib → Frameworks/"
  fi
fi
# 同理归位 TweakLoader / TestJITLess：xcodegen embed 的 dylib 落在 App 根目录，
# 但上游 invokeAppMain 建的 symlink 目标是 App.app/Frameworks/TweakLoader.dylib。
# 崩溃实证：guest dlopen @loader_path/.../Tweaks/TweakLoader.dylib 失败 → guest 起不来。
for DYLIB in TweakLoader TestJITLess; do
  if [ -f "$APP/$DYLIB.dylib" ]; then
    mkdir -p "$APP/Frameworks"
    mv -f "$APP/$DYLIB.dylib" "$APP/Frameworks/$DYLIB.dylib"
    echo "  已移动 $DYLIB.dylib → Frameworks/"
  elif [ ! -f "$APP/Frameworks/$DYLIB.dylib" ]; then
    DS_SRC=$(find "$ARCHIVE_PATH" -name "$DYLIB.dylib" -type f 2>/dev/null | head -1)
    if [ -n "$DS_SRC" ]; then
      mkdir -p "$APP/Frameworks"
      cp -f "$DS_SRC" "$APP/Frameworks/$DYLIB.dylib"
      echo "  已从 archive 补拷 $DYLIB.dylib → Frameworks/"
    fi
  fi
  if [ ! -f "$APP/Frameworks/$DYLIB.dylib" ]; then
    echo "致命错误: 包内缺少 Frameworks/$DYLIB.dylib！guest 启动 dlopen 会失败（闪回宿主 UI）。请在 project.yml 声明 $DYLIB target 并 embed。" >&2
    exit 1
  fi
done
# CydiaSubstrate.framework 也要在 Frameworks/（TweakLoader 注入 guest 后 dlopen 它）
if [ ! -d "$APP/Frameworks/CydiaSubstrate.framework" ]; then
  echo "致命错误: 包内缺少 Frameworks/CydiaSubstrate.framework！TweakLoader 依赖它。请在 project.yml 用 framework: 依赖 embed。" >&2
  exit 1
fi

ZSIGN_DYLIB="$APP/Frameworks/ZSign.dylib"
if [ ! -f "$ZSIGN_DYLIB" ]; then
  echo "致命错误: 包内缺少 Frameworks/ZSign.dylib！无 JIT 环境 guest 无法签名/启动。请在 project.yml 声明 ZSign target 并 embed。" >&2
  exit 1
fi
if ! strings "$ZSIGN_DYLIB" | grep -q 'ZSigner'; then
  echo "致命错误: ZSign.dylib 未导出 ZSigner 类，签名会失败。" >&2
  exit 1
fi
if ! otool -L "$ZSIGN_DYLIB" | grep -q 'OpenSSL.framework/OpenSSL'; then
  echo "致命错误: ZSign.dylib 未链接 OpenSSL.framework。" >&2
  exit 1
fi
if ! grep -q 'LCCertificateData' "$ENGINE_SRC"; then
  echo "致命错误: LCEngineEntry.m 缺少 JIT-less 证书导入实现（LCCertificateData）。" >&2
  exit 1
fi
if [ ! -f "Sources/Container/JITLessCertificateView.swift" ]; then
  echo "致命错误: 缺少 JIT-less 证书管理界面。" >&2
  exit 1
fi

# 2026-11-24 启动闪退事故防回归：ZSign 绝不能被静态链接进主可执行文件。
# xcodegen 对 `- target: ZSign` 默认 link: true，会把编译机的
# DYLIB_INSTALL_NAME_BASE=/usr/local/lib 写进主程序 LC_LOAD_DYLIB，
# 真机 dyld 找不到该绝对路径 → SIGABRT，界面全黑，且发生在任何 UI 之前。
MAIN_EXE=$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$APP/Info.plist")
BAD_DYLIB=$(otool -L "$APP/$MAIN_EXE" 2>/dev/null | grep -E '/(usr/local|home/|Users/|opt/homebrew)' || true)
if [ -n "$BAD_DYLIB" ]; then
  echo "致命错误: 主可执行文件静态链接了编译机绝对路径的动态库，真机启动必闪退：" >&2
  echo "$BAD_DYLIB" >&2
  echo "修复：project.yml 主 App 对 ZSign 依赖必须 link: false，且 ZSign 设 DYLIB_INSTALL_NAME_BASE: '@rpath'。" >&2
  exit 1
fi
if otool -L "$APP/$MAIN_EXE" 2>/dev/null | grep -q 'ZSign.dylib'; then
  echo "致命错误: 主可执行文件仍链接 ZSign.dylib（应为运行时 dlopen，不进 LC_LOAD_DYLIB）。" >&2
  exit 1
fi
# ZSign 自身 install name 也必须是 @rpath，否则被任何 target 链接都会带绝对路径。
ZSIGN_ID=$(otool -D "$ZSIGN_DYLIB" 2>/dev/null | tail -n +2 | head -1 | tr -d ' ')
case "$ZSIGN_ID" in
  @rpath/ZSign.dylib) ;;
  *)
    echo "致命错误: ZSign.dylib install name=[$ZSIGN_ID]，应为 @rpath/ZSign.dylib。" >&2
    exit 1
    ;;
esac
# 主 App runpath 必须包含 @executable_path/Frameworks，dlopen 才能解析 @rpath/OpenSSL。
if ! otool -l "$APP/$MAIN_EXE" 2>/dev/null | grep -A2 'LC_RPATH' | grep -q '@executable_path/Frameworks'; then
  echo "致命错误: 主可执行文件缺少 LC_RPATH=@executable_path/Frameworks，ZSign/OpenSSL 无法加载。" >&2
  exit 1
fi
echo "  dyld 链路校验通过（无绝对路径链接 + ZSign @rpath + runpath 完整）"

# 无密码 p12 必须能导入：hasJITLessCertificate 不得要求 pass.length>0，
# 且导入时空密码要存成 @""（非 nil），否则上游 certificatePassword 为 nil → JIT 检查失败。
if grep -q 'return data.length > 0 && pass.length > 0' "$ENGINE_SRC"; then
  echo "致命错误: hasJITLessCertificate 仍要求密码非空，无密码 p12 会被误判为导入失败。" >&2
  exit 1
fi
if ! grep -q 'password ?: @""' "$ENGINE_SRC"; then
  echo "致命错误: 导入证书时未把空密码存成 @\"\"，上游会把它当 nil 触发 JIT 检查。" >&2
  exit 1
fi
if grep -q 'SecPKCS12Import' "$ENGINE_SRC"; then
  echo "致命错误: JIT-less 证书校验仍依赖 SecPKCS12Import，会拒绝 CodeSignKit 生成的无 MAC p12。" >&2
  exit 1
fi
if ! grep -q 'storeJITLessCertificate' "$ENGINE_SRC" || ! grep -q 'setObject:p12Data forKey:kTNBKeyCertData' "$ENGINE_SRC"; then
  echo "致命错误: JIT-less 证书未按原始 p12 字节保存，可能破坏已导入证书。" >&2
  exit 1
fi
if ! grep -q 'TNBCertificateImport.validate' Sources/Container/JITLessCertificateView.swift || \
   ! grep -q 'TNBCertificateImport.validate' Sources/Container/BootstrapCenterView.swift; then
  echo "致命错误: 证书导入入口缺少统一 p12 校验。" >&2
  exit 1
fi
if ! grep -q 'TNBLastGuestLaunchError' "$ENGINE_SRC"; then
  echo "致命错误: guest 启动失败原因未透传到 UI，会退化为「点 App 无提示回落主界面」。" >&2
  exit 1
fi
echo "  JIT-less 签名链路校验通过（ZSign.dylib + 证书导入 + 无密码支持 + 错误透传 + UI 均在）"

# Husk 翻译层（安卓 APK 运行引擎）构建期铁证
echo "==> 校验 Husk 翻译层（APK 运行引擎）"
if [ ! -d "$APP/Frameworks/HuskyEngine.framework" ]; then
  echo "致命错误: 包内缺少 Frameworks/HuskyEngine.framework！翻译层未编入。请检查 project.yml 的 HuskyEngine target。" >&2
  exit 1
fi
HUSKY_BIN="$(find "$APP/Frameworks/HuskyEngine.framework" -maxdepth 1 -type f \( -name HuskyEngine -o -name Husky \) -print -quit)"
if [ -z "$HUSKY_BIN" ] || [ ! -x "$HUSKY_BIN" ] || ! file "$HUSKY_BIN" | grep -q 'Mach-O'; then
  echo "致命错误: HuskyEngine.framework 缺少可执行的 Mach-O 二进制，翻译层无法运行。" >&2
  exit 1
fi
if ! find "$APP" -name 'libANGLE-shared.dylib' | grep -q .; then
  echo "致命错误: 包内缺少 libANGLE-shared.dylib！游戏渲染会失败。检查 project.yml 资源段。" >&2
  exit 1
fi
if ! find "$APP" -name 'cacert.pem' | grep -q .; then
  echo "警告: 包内缺少 cacert.pem，游戏的 HTTPS 证书校验可能失败。"
fi
# 加号菜单 APK 入口（源码级校验，Swift 字符串编译后会被拆分，字节流搜不到）
# 入口在「树🌲应用」Tab 的 ContainerRootView 加号里（不在侧载页 AppsViewController）。
CONTAINER_SRC="Sources/Container/ContainerRootView.swift"
for needle in 'showAPK' '安装安卓 APK' 'HuskyAPKView()' 'confirmationDialog'; do
  if ! grep -q "$needle" "$CONTAINER_SRC"; then
    echo "致命错误: 树🌲应用 加号缺少 APK 入口（${needle}）。检查 ContainerRootView.swift。" >&2
    exit 1
  fi
done
if ! grep -q 'org.android.package-archive' project.yml; then
  echo "致命错误: project.yml 未声明 .apk 文档类型，文件选择器选不了 APK。" >&2
  exit 1
fi
# JIT-less AOT 链路：bridge 必须暴露转换 API，Swift 必须在 launch 前调用，
# 否则 APK 里的 .so 无法转成签名 dylib，游戏会全部卡在加载原生库（黑屏）。
if ! grep -q 'prepareAOTForAPKs' vendor/husk/bridge/HuskyEngine.m; then
  echo "致命错误: HuskyEngine.m 缺少 prepareAOTForAPKs（JIT-less AOT 转换未接）。" >&2
  exit 1
fi
if ! grep -q 'husk_codesign_chain_from_executable' vendor/husk/bridge/HuskyEngine.m; then
  echo "致命错误: HuskyEngine.m 未提取 App 证书链，签名 dylib 不会被 iOS 信任。" >&2
  exit 1
fi
if ! grep -q 'prepareAOT(apkPaths:' Sources/Container/HuskyGameView.swift; then
  echo "致命错误: HuskyGameView 未在 launch 前调用 AOT 转换。" >&2
  exit 1
fi
echo "  Husk 翻译层校验通过（framework + ANGLE + 证书 + 加号入口 + AOT 转换 + APK 文档类型）"

echo "==> [1.9/4] 校验全 App 玻璃与时间戳版本号"
if ! grep -q 'backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterial)' Sources/Container/GlassChrome.swift; then
  echo "致命错误: GlassChrome.swift 未使用系统 backgroundEffect 毛玻璃（v1 插子视图会穿模）。" >&2
  exit 1
fi
if grep -q 'tnbGlassNavLayout\|insertSubview(blur' Sources/Container/GlassChrome.swift; then
  echo "致命错误: GlassChrome.swift 仍含 swizzler/insertSubview 穿模实现。" >&2
  exit 1
fi
if ! grep -q 'GlassChrome.install()' upstream/openSSS/AltStore/main.swift; then
  echo "致命错误: main.swift 未安装 GlassChrome，导航栏/Tab 栏玻璃不会生效。" >&2
  exit 1
fi
# 注意：不能 `strings | grep -q`。二进制大时 grep -q 命中即退出会让 strings
# 收到 SIGPIPE（"failed to flush output"），在 pipefail 下被误判为校验失败。
TNB_STRINGS=$(mktemp)
strings "$APP/$MAIN_EXE" > "$TNB_STRINGS" 2>/dev/null || true
if ! grep -q 'TNB_GLASS_APPEARANCE_V2' "$TNB_STRINGS"; then
  echo "致命错误: 主二进制缺少 TNB_GLASS_APPEARANCE_V2，v2 玻璃实现未编入。" >&2
  rm -f "$TNB_STRINGS"
  exit 1
fi
rm -f "$TNB_STRINGS"
SHORT_VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Info.plist" 2>/dev/null || true)
BUILD_VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP/Info.plist" 2>/dev/null || true)
if ! echo "$SHORT_VER" | grep -Eq '^1\.0\.[0-9]{6}$'; then
  echo "致命错误: CFBundleShortVersionString=[$SHORT_VER] 不是 1.0.YYMMDD 时间戳格式。" >&2
  exit 1
fi
if ! echo "$BUILD_VER" | grep -Eq '^[0-9]{12}$'; then
  echo "致命错误: CFBundleVersion=[$BUILD_VER] 不是 YYYYMMDDHHMM 时间戳格式。" >&2
  exit 1
fi
echo "  全 App 玻璃 + 时间戳版本号校验通过（${SHORT_VER} / ${BUILD_VER}）"
OUT="build/TreeNB-${BUILD_VER}-unsigned.ipa"

# ★ B1w 硬校验：多 Apple ID 保险库必须完整进包（新源码 + 三处注入）
VAULT_SRC="Sources/Container/TNBAccountVault.swift"
VAULT_VIEW="Sources/Container/TNAccountVaultView.swift"
[ -f "$VAULT_SRC" ] && [ -f "$VAULT_VIEW" ] || {
  echo "致命错误: 多 Apple ID 保险库源码缺失。" >&2; exit 1
}
grep -q 'showAccountVault' "$ROOT_VIEW" || {
  echo "致命错误: 顶栏二级菜单缺少 Apple ID 保险库入口。" >&2; exit 1
}
for f in upstream/openSSS/AltStore/Core/Components/Keychain.swift \
         upstream/openSSS/SideStore/Utils/importexport/ImportExport.swift \
         upstream/openSSS/AltStore/Shell/AppleIDsViewController.swift; do
  grep -q 'TreeNB\[B1w\]' "$f" || {
    echo "致命错误: 多账号保险库补丁未注入 ${f}。" >&2; exit 1
  }
done
grep -q 'TreeNB\[B1w2\]' upstream/openSSS/AltStore/Shell/AppleIDsViewController.swift || {
  echo "致命错误: 普通 Apple ID 登录成功后未自动收编进保险库。" >&2; exit 1;
}
grep -q 'var certificates: \[TNBCertificateRecord\]?' "$VAULT_SRC" || {
  echo "致命错误: 保险库缺少按团队隔离的证书存储。" >&2; exit 1;
}
grep -q 'case missingCredentials' "$VAULT_SRC" || {
  echo "致命错误: 保险库缺少无凭据账号保护，切换会写入半成品状态。" >&2; exit 1;
}
B1U2_KEYCHAIN="upstream/openSSS/AltStore/Core/Components/Keychain.swift"
B1U2_MANAGER="upstream/openSSS/SideStore/Core/Certificates/CertificateManager.swift"
B1U2_VM="upstream/openSSS/SideStore/Views/Settings/Advanced/Certificates/CertificatesViewModel.swift"
B1U2_ROW="upstream/openSSS/SideStore/Views/Settings/Advanced/Certificates/CertificateRowView.swift"
B1U2_ACTIVE="upstream/openSSS/SideStore/Views/Settings/Advanced/Certificates/ActiveCertSectionView.swift"
B1U2_LIST="upstream/openSSS/SideStore/Views/Settings/Advanced/Certificates/CertificatesListView.swift"
B1U2_IMPORT="upstream/openSSS/SideStore/Utils/importexport/ImportExport.swift"
B1U2_APPLEIDS="upstream/openSSS/AltStore/Shell/AppleIDsViewController.swift"
for f in "$B1U2_KEYCHAIN" "$B1U2_MANAGER" "$B1U2_VM" "$B1U2_ROW" \
         "$B1U2_ACTIVE" "$B1U2_LIST" "$B1U2_IMPORT" "$B1U2_APPLEIDS"; do
  grep -q 'TreeNB\[B1u2\]' "$f" || {
    echo "致命错误: 多证书切换补丁未写入 ${f}。" >&2; exit 1;
  }
done
grep -q 'Label("使用此证书签名", systemImage: "checkmark.seal")' "$B1U2_ROW" || {
  echo "致命错误: 证书列表缺少可见切换按钮。" >&2; exit 1;
}
grep -q 'activateStoredCertificate(serialNumber:' "$B1U2_MANAGER" || {
  echo "致命错误: 证书切换未使用原始 p12 激活入口。" >&2; exit 1;
}
grep -q 'importP12Certificate' "$B1U2_MANAGER" || {
  echo "致命错误: 首次 p12 导入未保留原始字节与密码。" >&2; exit 1;
}
grep -q 'preserveExistingP12: Bool = true' "$B1U2_MANAGER" || {
  echo "致命错误: 证书刷新仍可能重新导出并覆盖原始 p12。" >&2; exit 1;
}
grep -q 'replaceExistingP12: Bool = false' "$B1U2_MANAGER" || {
  echo "致命错误: 远程公钥刷新可能覆盖本地私钥。" >&2; exit 1;
}
grep -q 'importedCertPassword_' "$B1U2_KEYCHAIN" || {
  echo "致命错误: 每张证书缺少独立密码存储。" >&2; exit 1;
}
if grep -q 'saveLocalCertificate(altCert)' "$B1U2_VM"; then
  echo "致命错误: 证书页仍有重新导出 p12 的导入路径。" >&2; exit 1;
fi
if [ "$(grep -c 'importP12Certificate(certData' "$B1U2_VM")" -ne 3 ]; then
  echo "致命错误: 三种 p12 导入密码路径未全部原样保存。" >&2; exit 1;
fi
if [ "$(grep -c '可在下方证书列表点「使用此证书签名」切换' "$B1U2_ACTIVE")" -ne 1 ]; then
  echo "致命错误: 当前证书切换说明重复或缺失。" >&2; exit 1;
fi
if grep -q 'setActiveCertificate(altCert)' "$B1U2_IMPORT"; then
  echo "致命错误: 账号备份恢复仍会重新导出证书。" >&2; exit 1;
fi
grep -q 'activateStoredCertificate(serialNumber: best.certificate.serialNumber)' "$B1U2_APPLEIDS" || {
  echo "致命错误: Apple ID 团队匹配未原样激活证书。" >&2; exit 1;
}
IDVG_SRC="upstream/openSSS/Dependencies/minimuxer/DeviceGateway/idevice/IdeviceGateway.swift"
grep -q 'TreeNB\[B1p\]' "$IDVG_SRC" || {
  echo "致命错误: RemoteRP 持久身份补丁未写入。" >&2; exit 1;
}
grep -q 'pairable_host_prepare_with_file' "$IDVG_SRC" || {
  echo "致命错误: Swift 配对路径未调用持久身份 FFI。" >&2; exit 1;
}
grep -q 'TreeNB_Host_Identity.plist' "$IDVG_SRC" || {
  echo "致命错误: RemoteRP 缺少稳定主机身份文件。" >&2; exit 1;
}
grep -q 'txtRecords\["identifier"\] == identifier' "$IDVG_SRC" || {
  echo "致命错误: 配对服务 identifier 一致性校验缺失。" >&2; exit 1;
}
PAIR_MGMT_SRC="upstream/openSSS/SideStore/Views/Settings/Advanced/PairingFile/PairingFileManagementView.swift"
grep -q 'TreeNB\[B1p\]' "$PAIR_MGMT_SRC" || {
  echo "致命错误: 本地删除与系统取消配对的说明缺失。" >&2; exit 1;
}
grep -q 'private let gatewayFFIQueue' "$IDVG_SRC" || {
  echo "致命错误: Minimuxer FFI 串行化补丁未写入，重签仍可能并发释放 AFC 句柄。" >&2; exit 1;
}
if grep -q 'try await withFFIDispatch {' "$IDVG_SRC"; then
  echo "致命错误: IdeviceGateway 仍有绕过串行队列的 FFI 调用。" >&2; exit 1
fi
if grep -q '^        defer { idevice_pairing_file_free(tempPairingFile) }' "$IDVG_SRC"; then
  echo "致命错误: pairing file 所有权释放路径错误，可能导致双重释放。" >&2; exit 1
fi
if [ "$(grep -c 'idevice_pairing_file_free(tempPairingFile)' "$IDVG_SRC")" -ne 2 ]; then
  echo "致命错误: TCP provider 创建失败时的 pairing file 释放路径不完整。" >&2; exit 1
fi
grep -q 'parseCertificate(derData: der)' "$VAULT_SRC" || {
  echo "致命错误: 证书团队识别仍使用 DER 明文匹配，OU 解析修复未进包。" >&2; exit 1
}
if grep -q 'NSRegularExpression(pattern: "OU=' "$VAULT_SRC"; then
  echo "致命错误: 保险库仍在 DER 中搜索明文 OU=，正常 p12 会识别失败。" >&2; exit 1
fi
grep -q 'guard let storedCertificate else { throw TNVaultError.missingCertificate }' "$VAULT_SRC" || {
  echo "致命错误: 切换账号缺少证书前置保护，仍可能清空当前证书。" >&2; exit 1
}
MM_PKG_SRC="upstream/openSSS/Dependencies/minimuxer/Package.swift"
MM_API_SRC="upstream/openSSS/Dependencies/minimuxer/Sources/MinimuxerApi.swift"
if grep -q 'LibimobiledeviceGateway' "$MM_PKG_SRC"; then
  echo "致命错误: Minimuxer 仍链接 C gateway，misagent ABI 冲突会复现。" >&2; exit 1
fi
if grep -q 'import LibimobiledeviceGateway' "$MM_API_SRC"; then
  echo "致命错误: MinimuxerApi 仍导入 C gateway。" >&2; exit 1
fi
grep -q '\.product(name: "OpenSSL", package: "RemotePairingKit")' "$MM_PKG_SRC" || {
  echo "致命错误: Minimuxer 缺少直接 OpenSSL 依赖，ZSign 会找不到 openssl/ocsp.h。" >&2; exit 1
}
python3 - "$IDVG_SRC" <<'PYB1ERRVERIFY'
import re
import sys

source = open(sys.argv[1], encoding='utf-8').read()
business, marker, helper = source.partition('// ===== TreeNB[B1err]')
if not marker:
    raise SystemExit('致命错误: IdeviceFfiError 入口指针防护未写入。')
dereference = r'\b([A-Za-z_][A-Za-z0-9_]*Err|\berr)\.pointee\b'
if re.search(dereference, business):
    raise SystemExit('致命错误: IdeviceGateway 仍有未保护的错误结构体解引用。')
if re.search(r'\b[A-Za-z_][A-Za-z0-9_]*Err\.pointee\b', helper):
    raise SystemExit('致命错误: B1err 安全读取器自身结构不完整。')
if helper.count('err.pointee') != 3 or 'guard let err, tnbPtrOK(err)' not in helper:
    raise SystemExit('致命错误: B1err 安全读取器缺少完整指针门禁。')
if 'let sub_code: Int32' not in helper or 'let message: UnsafePointer<CChar>?' not in helper:
    raise SystemExit('致命错误: B1err 快照字段与 IdeviceFfiError ABI 不一致。')
PYB1ERRVERIFY
TNB_FFI_STRINGS=$(mktemp)
strings "$APP/$MAIN_EXE" > "$TNB_FFI_STRINGS" 2>/dev/null || true
if ! grep -q 'com.treenb.idevice.ffi' "$TNB_FFI_STRINGS"; then
  rm -f "$TNB_FFI_STRINGS"
  echo "致命错误: 主二进制缺少 B1t 串行 FFI 队列标记，补丁没有真正编入。" >&2; exit 1
fi
for marker in 'TNB_FFI_GUARD_B1ERR' 'guest-launch.log' 'sideload.log' 'TreeNB.OperationError' 'sideload.' 'zhuxiandong@gmail.com' 'code signature invalid'; do
  grep -q "$marker" "$TNB_FFI_STRINGS" || {
    rm -f "$TNB_FFI_STRINGS"
    echo "致命错误: 主二进制缺少诊断/修复标记 ${marker}。" >&2; exit 1
  }
done
rm -f "$TNB_FFI_STRINGS"
grep -q 'TreeNB\[B1x\]' "upstream/openSSS/AltStore/Authentication/ResignAltStoreViewController.swift" || {
  echo "致命错误: 重签安装终止提示未中文化（B1x）。" >&2; exit 1
}
for f in upstream/openSSS/SideStore/Core/BackgroundServices/BackgroundAudioService.swift \
         upstream/openSSS/SideStore/Core/BackgroundServices/BackgroundLocationService.swift \
         upstream/openSSS/SideStore/Core/BackgroundServices/BackgroundService.swift; do
  grep -q 'TreeNB\[B1y\]' "$f" || {
    echo "致命错误: 启动期 CoreLocation 防闪退补丁未写入 ${f}。" >&2; exit 1
  }
done
if [ -f "build/idevice-src/idevice/src/services/afc/packet.rs" ]; then
  grep -q 'TreeNB\[B1z\]' "build/idevice-src/idevice/src/services/afc/packet.rs" || {
    echo "致命错误: AFC MakeDir realloc 防闪退补丁未写入（B1z）。" >&2; exit 1
  }
else
  echo "警告: 找不到 build/idevice-src/.../packet.rs，跳过 B1z 校验" >&2
fi
DIAG_SRC="Sources/Container/TNBErrorGuideView.swift"
[ -f "$DIAG_SRC" ] || {
  echo "致命错误: 内置错误对照与反馈页面缺失。" >&2; exit 1
}
grep -q 'showDiagnostics' "$ROOT_VIEW" || {
  echo "致命错误: 容器菜单缺少错误对照与日志入口。" >&2; exit 1
}
for marker in 'recordGuestDiagnostic' 'recordSideloadDiagnostic' 'recordGuestError' 'recordSideloadError' 'clearGuestLog' 'clearSideloadLog' 'zhuxiandong@gmail.com'; do
  grep -q "$marker" "$ENGINE_SRC" "$DIAG_SRC" || {
    echo "致命错误: guest 独立日志/反馈链路缺少 ${marker}。" >&2; exit 1
  }
done
LOGGED_ERROR_SRC="upstream/openSSS/AltStore/Core/Model/LoggedError.swift"
grep -q 'TreeNB\[B1diag\]' "$LOGGED_ERROR_SRC" || {
  echo "致命错误: 侧载管线最终错误未接入独立日志。" >&2; exit 1
}
grep -q 'LCEngineEntry.recordSideloadDiagnostic' "$LOGGED_ERROR_SRC" || {
  echo "致命错误: 侧载独立错误日志调用缺失。" >&2; exit 1
}
if grep -q 'LCEngineEntry.recordGuestDiagnostic' "$LOGGED_ERROR_SRC"; then
  echo "致命错误: 侧载错误仍写入 guest 日志。" >&2; exit 1
fi
echo "  多 Apple ID 保险库（B1w/B1w2）、多证书原样切换（B1u2）、安装提示（B1x）、启动保活（B1y）、FFI 生命周期（B1t/B1err）、AFC（B1z）、侧载与 guest 错误对照及反馈校验通过"

# ★ B1j 硬校验（2026-11-27 闪退根因）：启动期强制设备往返必须已移除，
# 否则 LocalDevVPN 开着时 fetchUDID(forceLive:true) 触发 minimuxer FFI
# strlen(NULL) → SIGSEGV（真机 .ips 09:05 已确认）。
BOOTMGR_SRC="upstream/openSSS/SideStore/AppBootManager.swift"
if [ -f "$BOOTMGR_SRC" ]; then
  if ! grep -q 'TreeNB\[B1j\]' "$BOOTMGR_SRC"; then
    echo "致命错误: AppBootManager 未打 B1j 补丁（启动期强制设备往返未移除，VPN 开着会闪退）。" >&2
    exit 1
  fi
  if grep -q 'fetchUDID(forceLive: true)' "$BOOTMGR_SRC"; then
    echo "致命错误: AppBootManager 仍残留启动期 fetchUDID(forceLive: true)。" >&2
    exit 1
  fi
  echo "  B1j 启动期防闪退校验通过（无强制设备往返）"
else
  echo "警告: 找不到 ${BOOTMGR_SRC}，跳过 B1j 校验" >&2
fi

echo "==> [2/4] 移除签名残留（无签名包）"
find "$APP" -type d -name "_CodeSignature" -exec rm -rf {} + 2>/dev/null || true

echo "==> [3/4] ad-hoc 签名主可执行与 appex（ldid，占位 entitlements）"
if command -v ldid >/dev/null 2>&1; then
  EXE=$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$APP/Info.plist")
  if [ -f "config/TreeNB_adhoc.xml" ]; then
    ldid -Sconfig/TreeNB_adhoc.xml "$APP/$EXE"
  else
    ldid -S "$APP/$EXE"
  fi
  find "$APP/PlugIns" -name "*.appex" -type d 2>/dev/null | while read -r appex; do
    AEXE=$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$appex/Info.plist" 2>/dev/null || true)
    [ -n "$AEXE" ] && ldid -S "$appex/$AEXE" || true
  done
else
  echo "  警告：未安装 ldid，跳过 ad-hoc 签名（CI 镜像通常自带或由 brew 安装）"
fi

echo "==> [4/4] 打包 IPA"
(cd build && zip -qr "$(basename "$OUT")" Payload -x "._*" -x ".DS_Store" -x "__MACOSX")
touch -t "${BUILD_VER:0:4}${BUILD_VER:4:2}${BUILD_VER:6:2}${BUILD_VER:8:2}${BUILD_VER:10:2}.00" "$OUT"

echo "完成: $OUT"
