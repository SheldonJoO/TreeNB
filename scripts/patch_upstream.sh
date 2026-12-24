#!/usr/bin/env bash
# patch_upstream.sh —— 把上游 openSSS / TreeNewBee 源码自动改造成 TreeNB 单包结构
#
# 前置：prepare_dependencies.sh 已把源码放到 upstream/openSSS 与 upstream/TreeNewBee。
# 本脚本做"结构性删除 + 身份归一 + Widget 并入"，是可重复执行的幂等补丁。
# 所有改动都打日志，失败即停（set -e）。
#
# 对应 docs/启动链改造设计.md §3 的分文件清单。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SSS="$ROOT/upstream/openSSS"
LC="$ROOT/upstream/TreeNewBee"

# 共享路径变量（`set -u` 下必须先定义再用）。历史上散落在各段重复定义，
# B1g5/B1g7 的闪屏补丁位于 B1c 之前，故统一提到顶部，避免 unbound variable。
SCENEDELEGATE="$SSS/AltStore/SceneDelegate.swift"
LAUNCHVC="$SSS/AltStore/LaunchViewController.swift"

log()  { printf '\033[1;34m[patch]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[warn]\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m[ ok ]\033[0m %s\n' "$*"; }

[ -d "$SSS/AltStore" ] || { echo "缺少 $SSS，先跑 prepare_dependencies.sh" >&2; exit 1; }
[ -d "$LC/LiveContainer" ] || { echo "缺少 $LC，先跑 prepare_dependencies.sh" >&2; exit 1; }

# ---------------------------------------------------------------------------
# A0. App 图标：用 config/AppIcon（用户提供的电路树图）覆盖上游 openSSS 图标。
# 上游每次都是干净 tarball，所以每轮构建都必须重铺。全套尺寸 + Contents.json
# 一起复制，尺寸清单与 appiconset 一致（20/29/40/50/57/60/72/76/80/87/100/1024/114/120/144/152/167/180）。
# ---------------------------------------------------------------------------
log "A0. 铺 TreeNB App 图标"
ICONSET="$SSS/AltStore/Resources/Icons.xcassets/AppIcon.appiconset"
if [ -d "$ROOT/config/AppIcon" ] && [ -d "$ICONSET" ]; then
  cp "$ROOT/config/AppIcon/"*.png "$ICONSET/"
  ok "App 图标已铺（$(ls "$ROOT/config/AppIcon/"*.png | wc -l | tr -d ' ') 个尺寸）"
else
  echo "FATAL[A0]: 缺少 config/AppIcon 或上游 appiconset，无法铺图标" >&2
  exit 2
fi

# ---------------------------------------------------------------------------
# A0.1 AppLogo：关于页 / 启动页/Widget 兜底用的图片资源。
# 上游 AppLogo 是 openSSS 的 "oS" 图标，用户要求换成同一张电路树图。
# ---------------------------------------------------------------------------
log "A0.1 铺 TreeNB AppLogo（关于页 + 启动页）"
APPLOGO="$SSS/AltStore/Resources/Assets.xcassets/AppLogo.imageset"
WIDGET_APPLOGO="$SSS/AltWidget/Assets.xcassets/AppLogo.imageset"
if [ -d "$ROOT/config/AppLogo" ] && [ -d "$APPLOGO" ]; then
  cp "$ROOT/config/AppLogo/"*.png "$APPLOGO/"
  [ -d "$WIDGET_APPLOGO" ] && cp "$ROOT/config/AppLogo/"*.png "$WIDGET_APPLOGO/"
  ok "AppLogo 已铺（$(ls "$ROOT/config/AppLogo/"*.png | wc -l | tr -d ' ') 个尺寸，主 App + Widget）"
else
  echo "FATAL[A0.1]: 缺少 config/AppLogo 或上游 AppLogo.imageset" >&2
  exit 2
fi

# ---------------------------------------------------------------------------
# A0.2 版本号按构建时间戳递增。
# 用户约定：短版本 1.0.YYMMDD（如 1.0.261125），构建号 YYYYMMDDHHMM。
# 直接写进 Info.plist，避免依赖 xcodebuild 命令行覆盖（会冲掉 target 级设置）。
# ---------------------------------------------------------------------------
log "A0.2 写入时间戳版本号"
TNB_STAMP=$(TZ=Asia/Shanghai date +%Y%m%d%H%M)
TNB_SHORT="1.0.${TNB_STAMP:2:6}"
python3 - "$ROOT/config/TreeNB-Info.plist" "$ROOT/config/AltWidget-Info.plist" "$ROOT/config/TreeNB.xcconfig" "$ROOT/project.yml" "$TNB_SHORT" "$TNB_STAMP" <<'PY'
import re, sys
short, build = sys.argv[5], sys.argv[6]
for path in sys.argv[1:3]:
    s = open(path, encoding='utf-8').read()
    s = re.sub(r'(<key>CFBundleShortVersionString</key>\s*<string>).*?(</string>)',
               lambda m: m.group(1) + short + m.group(2), s, count=1)
    s = re.sub(r'(<key>CFBundleVersion</key>\s*<string>).*?(</string>)',
               lambda m: m.group(1) + build + m.group(2), s, count=1)
    open(path, 'w', encoding='utf-8').write(s)

# xcodegen 会把 Info.plist 重新写成 $(MARKETING_VERSION) 占位符，
# 所以必须在 xcconfig 里也写死构建设置，archive 时才会真正替换。
xcconfig = sys.argv[3]
s = open(xcconfig, encoding='utf-8').read()
s = re.sub(r'(?m)^MARKETING_VERSION\s*=.*$', '', s)
s = re.sub(r'(?m)^CURRENT_PROJECT_VERSION\s*=.*$', '', s)
s = re.sub(r'(?m)^// TreeNB 时间戳版本号.*$', '', s)
s = re.sub(r'\n{3,}', '\n\n', s)
s = s.rstrip() + f"\n\n// TreeNB 时间戳版本号（patch_upstream.sh A0.2 每次构建写入）\nMARKETING_VERSION = {short}\nCURRENT_PROJECT_VERSION = {build}\n"
open(xcconfig, 'w', encoding='utf-8').write(s)

# 决定性方案：xcodegen 生成的 pbxproj 里有 target 级 MARKETING_VERSION=1.0，
# 优先级高于 xcconfig，导致 archive 仍写 1.0。直接把字面量写进
# project.yml 的 TreeNB target info.properties，xcodegen 会原样写进生成 plist。
project = sys.argv[4]
s = open(project, encoding='utf-8').read()
# 幂等：先移除上一次注入的行
s = re.sub(r'(?m)^.*TNB_VERSION_STAMP.*\n', '', s)
marker = "  TreeNB:\n"
pos = s.find(marker)
if pos < 0:
    raise SystemExit('FATAL[A0.2]: project.yml 缺少 TreeNB target')
ipos = s.find("    info:\n", pos)
if ipos < 0:
    raise SystemExit('FATAL[A0.2]: TreeNB target 缺少 info 段')
ppos = s.find("      properties:\n", ipos)
if ppos < 0:
    raise SystemExit('FATAL[A0.2]: TreeNB target 缺少 info.properties')
ins = ppos + len("      properties:\n")
injected = (
    f'        CFBundleShortVersionString: "{short}" # TNB_VERSION_STAMP\n'
    f'        CFBundleVersion: "{build}" # TNB_VERSION_STAMP\n'
)
s = s[:ins] + injected + s[ins:]
open(project, 'w', encoding='utf-8').write(s)
PY
ok "版本号已写：$TNB_SHORT ($TNB_STAMP)"

# ---------------------------------------------------------------------------
# A. TreeNewBee 侧：删除 openSSS-as-guest 的跳转分支
# ---------------------------------------------------------------------------
log "A. 删除 LC 侧的 openSSS 跳转分支"

# A1. 删除 openSSS 过场页（整个文件）
if [ -f "$LC/LiveContainerSwiftUI/Views/TreeOpenSSSTabView.swift" ]; then
  rm -f "$LC/LiveContainerSwiftUI/Views/TreeOpenSSSTabView.swift"
  ok "删除 TreeOpenSSSTabView.swift"
fi

# A2. 从 LCTabView 移除整个 openSSS Tab item
# 早期按行启发式删除会留下一个孤立的 `}`（TabView 里少一个 item），
# 导致 Swift 报 "expected declaration / extraneous '}' at top level"，
# 后续 sharedModel / errorInfo 等一堆 cannot find 都是级联误报。
# 现在改成：从 TreeOpenSSSTabView() 起，一直删到它对应的 .tag(...) 行（含），
# 按 Swift 语法保证括号配对。
if [ -f "$LC/LiveContainerSwiftUI/Views/LCTabView.swift" ]; then
  python3 - "$LC/LiveContainerSwiftUI/Views/LCTabView.swift" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
before = s
if 'TREENB_OPENS_TAB_REMOVED' not in s:
    lines = s.splitlines(keepends=True)
    out, i, removed = [], 0, False
    while i < len(lines):
        if 'TreeOpenSSSTabView' in lines[i]:
            # 吞掉整个 item：TreeOpenSSSTabView() → .tabItem { ... } → .tag(...)
            while i < len(lines) and not (
                '.tag(LCTabIdentifier.openSSS)' in lines[i] or '.tag(.openSSS)' in lines[i]
            ):
                i += 1
            i += 1  # 跳过 .tag 行
            while i < len(lines) and not lines[i].strip():
                i += 1  # 跳过尾随空行
            removed = True
            continue
        out.append(lines[i])
        i += 1
    s = ''.join(out)
    s = s.replace(
        '// TreeNewBee: 三个 Tab —— openSSS 放最左，点它一键进入内置 openSSS',
        '// TreeNB: 两个 Tab —— App 与设置；openSSS 已是主 App 本身，无过场页'
    )
    if removed:
        s = '// TREENB_OPENS_TAB_REMOVED: 单包架构，不再把 openSSS guest 化\n' + s
    open(p, 'w', encoding='utf-8').write(s)
print('  LCTabView.swift: %s' % ('已改' if s != before else '无需改（已幂等）'))
PY
fi

# A3. 保留 openSideStore() 入口但改成单包 no-op
# 不能整个删函数：LCAppListView / LCMultiLCManagementView 仍在调用它，
# 删除后会产生 cannot find 'openSideStore' 成员错误。TreeNB 下 openSSS 就是主 App，
# 这些调用的正确语义就是"不再跳转、直接返回"。
if [ -f "$LC/LiveContainerSwiftUI/Utilities/LCUtilsExtensions.swift" ]; then
  python3 - "$LC/LiveContainerSwiftUI/Utilities/LCUtilsExtensions.swift" <<'PY'
import sys, re
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'TREENB_SIDESTORE_LAUNCH_DISABLED' not in s:
    pat = re.compile(r'\n\s*static func openSideStore\([^)]*\)\s*\{')
    m = pat.search(s)
    if m:
        k = s.find('{', m.end() - 1)
        depth = 0
        while k < len(s):
            if s[k] == '{':
                depth += 1
            elif s[k] == '}':
                depth -= 1
                if depth == 0:
                    k += 1
                    break
            k += 1
        replacement = '''
    // TREENB_SIDESTORE_LAUNCH_DISABLED: openSSS 已是主 App，不再拉起 guest。
    // 保留签名只为兼容现有调用点，所有调用都在此直接返回。
    static func openSideStore(delegate: LCAppModelDelegate? = nil, urlStr: String? = nil) {
        _ = delegate
        _ = urlStr
    }
'''
        s = s[:m.start()] + replacement + s[k:]
        open(p, 'w', encoding='utf-8').write(s)
        print('  LCUtilsExtensions.swift: openSideStore() 改为单包 no-op')
    else:
        print('  LCUtilsExtensions.swift: 未找到 openSideStore()')
else:
    print('  LCUtilsExtensions.swift: 已幂等（no-op 已注入）')
PY
fi

# A4. LCBootstrap.m 删除 LCOpenSideStore 分支（用 #if 0 完整包裹，保持可回溯）
if [ -f "$LC/LiveContainer/LCBootstrap.m" ]; then
  python3 - "$LC/LiveContainer/LCBootstrap.m" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
needle = 'if([lcUserDefaults boolForKey:@"LCOpenSideStore"]'
if needle in s and 'TREENB_GUEST_BRANCH_REMOVED' not in s:
    # 必须把整个 if 块用 #if 0 / #endif 成对包裹。早期版本只在 if 前插 #if 0
    # 没补 #endif，导致编译报 Unterminated conditional directive。
    idx = s.index(needle)
    line_start = s.rfind('\n', 0, idx) + 1
    indent = s[line_start:idx]
    brace_start = s.index('{', idx)
    depth, brace_end = 0, None
    for i in range(brace_start, len(s)):
        if s[i] == '{':
            depth += 1
        elif s[i] == '}':
            depth -= 1
            if depth == 0:
                brace_end = i + 1
                break
    if brace_end is None:
        print('  LCBootstrap.m: 找不到 if 块结束，跳过（请人工检查）')
    else:
        block = s[idx:brace_end]
        wrapped = ('#if 0 // TREENB_GUEST_BRANCH_REMOVED: openSSS 主壳化，不再作为 guest\n'
                   + indent + block + '\n'
                   + indent + '#endif')
        s = s[:idx] + wrapped + s[brace_end:]
        open(p, 'w', encoding='utf-8').write(s)
        print('  LCBootstrap.m: openSSS guest 分支已用 #if 0/#endif 完整屏蔽')
else:
    print('  LCBootstrap.m: 无需改或已改过')
PY
fi

# A4c. LCBootstrap.m 冷启动两个宿主相关全局量允许 TreeNB 覆盖。
# LiveContainerMain 开头无条件从宿主 Info.plist CFBundleURLTypes[0] 和
# containerURLForSecurityApplicationGroupIdentifier:appGroupID 现算 lcAppUrlScheme /
# lcAppGroupPath。单包重签后这两个来源都不可靠：URL scheme 可能被 SideStore/iloder
# 改写顺序，app group 可能拿不到（appGroupID 退回 @"Unknown" → containerURL 为 nil），
# 导致 guest 里 NSFileManager+GuestHooks 的 containerURL 崩、setContainerUsingByLC
# 用错 scheme。改为优先读 TreeNB 宿主在 UserDefaults 写的覆盖键，读不到才走原逻辑。
if [ -f "$LC/LiveContainer/LCBootstrap.m" ]; then
  python3 - "$LC/LiveContainer/LCBootstrap.m" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'TREENB_HOST_OVERRIDE' in s:
    print('  LCBootstrap.m: 宿主覆盖已注入（幂等）')
else:
    old_scheme = 'lcAppUrlScheme = NSBundle.mainBundle.infoDictionary[@"CFBundleURLTypes"][0][@"CFBundleURLSchemes"][0];'
    old_group = 'lcAppGroupPath = [[NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:[NSClassFromString(@"LCSharedUtils") appGroupID]] path];'
    new_scheme = '''// TREENB_HOST_OVERRIDE: 宿主可在 UserDefaults 注入正确的 URL scheme
    lcAppUrlScheme = [lcUserDefaults stringForKey:@"TNBHostUrlScheme"];
    if (!lcAppUrlScheme.length) {
        id urlTypes = NSBundle.mainBundle.infoDictionary[@"CFBundleURLTypes"];
        id urlType = [urlTypes isKindOfClass:NSArray.class] && [(NSArray *)urlTypes count] > 0
            ? [(NSArray *)urlTypes firstObject] : nil;
        id schemes = [urlType isKindOfClass:NSDictionary.class] ? urlType[@"CFBundleURLSchemes"] : nil;
        id scheme = [schemes isKindOfClass:NSArray.class] && [(NSArray *)schemes count] > 0
            ? [(NSArray *)schemes firstObject] : nil;
        lcAppUrlScheme = [scheme isKindOfClass:NSString.class] ? scheme : nil;
    }'''
    new_group = '''// TREENB_HOST_OVERRIDE: 宿主可注入已验证可用的 App Group 容器路径
    lcAppGroupPath = [lcUserDefaults stringForKey:@"TNBHostAppGroupPath"];
    if (!lcAppGroupPath.length) {
        lcAppGroupPath = [[NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:[NSClassFromString(@"LCSharedUtils") appGroupID]] path];
    }'''
    if old_scheme not in s or old_group not in s:
        raise SystemExit('FATAL[A4c]: LCBootstrap.m 冷启动赋值锚点缺失，拒绝跳过关键补丁')
    s = s.replace(old_scheme, new_scheme, 1).replace(old_group, new_group, 1)
    open(p, 'w', encoding='utf-8').write(s)
    print('  LCBootstrap.m: 宿主 URL scheme / App Group 覆盖已注入')
PY
fi

# A4g. guest 在 App Group 不可用时可能只存在于宿主 Documents 兜底目录。
# 上游二次查找绕过 TreeNB 已验证的宿主路径，直接请求 App Group；containerURL
# 返回 nil 后仍继续拼接路径，会误报 App bundle not found。
if [ -f "$LC/LiveContainer/LCBootstrap.m" ]; then
  python3 - "$LC/LiveContainer/LCBootstrap.m" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
marker = 'TREENB_SHARED_ROOT_FALLBACK'
if marker in s:
    print('  LCBootstrap.m: Documents 兜底根目录查找已注入（幂等）')
else:
    old = '''    if(!guestAppInfo) {
        NSURL *appGroupPath = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:[LCSharedUtils appGroupID]];
        appGroupFolder = [appGroupPath URLByAppendingPathComponent:@"LiveContainer"];
        bundlePath = [NSString stringWithFormat:@"%@/Applications/%@", appGroupFolder.path, selectedApp];
        guestAppInfo = [NSDictionary dictionaryWithContentsOfFile:[NSString stringWithFormat:@"%@/LCAppInfo.plist", bundlePath]];
        isSharedBundle = true;
    }'''
    new = '''    if(!guestAppInfo) {
        // TREENB_SHARED_ROOT_FALLBACK: 与宿主的双根目录安装/查找保持一致。
        NSString *hostGroupPath = [lcUserDefaults stringForKey:@"TNBHostAppGroupPath"];
        NSURL *appGroupPath = hostGroupPath.length
            ? [NSURL fileURLWithPath:hostGroupPath]
            : [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:[LCSharedUtils appGroupID]];
        if (!appGroupPath) appGroupPath = [NSURL fileURLWithPath:docPath];
        appGroupFolder = [appGroupPath URLByAppendingPathComponent:@"LiveContainer"];
        bundlePath = [NSString stringWithFormat:@"%@/Applications/%@", appGroupFolder.path, selectedApp];
        guestAppInfo = [NSDictionary dictionaryWithContentsOfFile:[NSString stringWithFormat:@"%@/LCAppInfo.plist", bundlePath]];
        isSharedBundle = true;
    }'''
    if old not in s:
        raise SystemExit('FATAL[A4g]: LCBootstrap.m 共享根目录查找锚点缺失，拒绝跳过关键补丁')
    s = s.replace(old, new, 1)
    open(p, 'w', encoding='utf-8').write(s)
    print('  LCBootstrap.m: Documents 兜底根目录查找已注入')
PY
fi

# A4h. 容器名同时来自宿主深链和 Widget 共享状态，必须在进入任何路径拼接前
# 校验。LCDataUUID 也可能是损坏的 plist 值，不能直接当 NSString 使用。
if [ -f "$LC/LiveContainer/LCBootstrap.m" ]; then
  python3 - "$LC/LiveContainer/LCBootstrap.m" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
marker = 'TREENB_CONTAINER_VALIDATION'
if marker in s:
    print('  LCBootstrap.m: 容器名与元数据类型校验已注入（幂等）')
else:
    old = '''    NSString* lastLaunchDataUUID;
    if(!isLiveProcess) {'''
    new = '''    // TREENB_CONTAINER_VALIDATION: 拒绝路径穿越与错误 plist 类型。
    if (selectedContainer && (![selectedContainer isKindOfClass:NSString.class] ||
        ![[NSUUID alloc] initWithUUIDString:selectedContainer])) {
        [lcUserDefaults setObject:@"Invalid guest container identifier." forKey:@"error"];
        [lcUserDefaults removeObjectForKey:@"selected"];
        [lcUserDefaults removeObjectForKey:@"selectedContainer"];
        return 1;
    }

    NSString* lastLaunchDataUUID;
    if(!isLiveProcess) {'''
    if old not in s:
        raise SystemExit('FATAL[A4h]: 容器名校验锚点缺失')
    s = s.replace(old, new, 1)
    old_uuid = '''    if(dataUUID == nil) {
        return @"Container not found!";
    }'''
    new_uuid = '''    if (![dataUUID isKindOfClass:NSString.class] || ![[NSUUID alloc] initWithUUIDString:dataUUID]) {
        return @"Invalid or missing guest container identifier.";
    }'''
    if old_uuid not in s:
        raise SystemExit('FATAL[A4h]: LCDataUUID 校验锚点缺失')
    s = s.replace(old_uuid, new_uuid, 1)
    open(p, 'w', encoding='utf-8').write(s)
    print('  LCBootstrap.m: 容器名与元数据类型校验已注入')
PY
fi

# A4e. LCBootstrap.m 建 TweakLoader symlink 时假设 tweakFolder 已存在，但上游
# 只有 LiveContainerSwiftUIApp（SwiftUI App 入口）会创建它。TreeNB 主壳是
# openSSS 的 UIKit App，那段 init 从不执行 → symlink() 因父目录不存在静默失败
# → guest dlopen "@loader_path/../../Tweaks/TweakLoader.dylib" 报 no such file。
# 另外上游用 fileExistsAtPath 判断断链不可靠，这里改成校验软链目标并强制重建。
if [ -f "$LC/LiveContainer/LCBootstrap.m" ]; then
  python3 - "$LC/LiveContainer/LCBootstrap.m" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'TREENB_TWEAKS_FIX' in s:
    print('  LCBootstrap.m: Tweaks symlink 修复已注入（幂等）')
else:
    old = '''    // Update TweakLoader symlink
    NSString *tweakLoaderPath = [tweakFolder stringByAppendingPathComponent:@"TweakLoader.dylib"];
    if (![fm fileExistsAtPath:tweakLoaderPath]) {
        remove(tweakLoaderPath.UTF8String);
        NSString *bundlePath = NSBundle.mainBundle.bundlePath;
        if([bundlePath hasSuffix:@"PlugIns/LiveProcess.appex"]) {
            // traverse back to LiveContainer.app
            bundlePath = bundlePath.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
        }
        NSString *target = [bundlePath stringByAppendingPathComponent:@"Frameworks/TweakLoader.dylib"];
        symlink(target.UTF8String, tweakLoaderPath.UTF8String);
    }'''
    new = '''    // TREENB_TWEAKS_FIX: 上游只在 LiveContainerSwiftUIApp 的 SwiftUI init 里创建
    // tweakFolder；TreeNB 主壳是 UIKit App，那段 init 从不执行，symlink() 会因
    // 父目录不存在静默失败 → guest dlopen TweakLoader.dylib 报 no such file。
    [fm createDirectoryAtPath:tweakFolder withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *tweakLoaderPath = [tweakFolder stringByAppendingPathComponent:@"TweakLoader.dylib"];
    {
        NSString *bundlePath = NSBundle.mainBundle.bundlePath;
        if([bundlePath hasSuffix:@"PlugIns/LiveProcess.appex"]) {
            bundlePath = bundlePath.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
        }
        NSString *target = [bundlePath stringByAppendingPathComponent:@"Frameworks/TweakLoader.dylib"];
        NSString *current = [fm destinationOfSymbolicLinkAtPath:tweakLoaderPath error:nil];
        if (![current isEqualToString:target] || ![fm fileExistsAtPath:tweakLoaderPath]) {
            remove(tweakLoaderPath.UTF8String);
            symlink(target.UTF8String, tweakLoaderPath.UTF8String);
        }
    }'''
    if old not in s:
        print('  LCBootstrap.m: 未找到 TweakLoader symlink 锚点，跳过（请人工检查）')
    else:
        s = s.replace(old, new, 1)
        open(p, 'w', encoding='utf-8').write(s)
        print('  LCBootstrap.m: Tweaks 目录/软链自愈已注入')
PY
fi

# A4f. 上游 LCBootstrap.m 在 iOS 26+ 硬性禁止纯 JIT 模式（两处 @available(iOS 26.0,*)
# 直接 return "JITLess mode is required"）。但 dyld_bypass_validation.m 的
# init_bypassDyldLibValidation() 在 iOS 27 代码里仍在调用，说明 JIT 绕过机制仍在。
# TreeNB 目标设备 iOS 27 + StikDebug 可开 JIT，故放开这两处限制，让有 JIT 时
# 走经典 JIT 路径（checkJITEnabled → init_bypassDyldLibValidation → dlopen guest）。
# 无 JIT 时下面原本的 checkJITEnabled 循环仍会兜底报错，不会静默失败。
if [ -f "$LC/LiveContainer/LCBootstrap.m" ]; then
  python3 - "$LC/LiveContainer/LCBootstrap.m" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
marker = 'TREENB_ALLOW_JIT_IOS26'
if marker in s:
    print('  LCBootstrap.m: iOS26+ JIT 解禁已注入（幂等）')
else:
    block = '''        if(@available(iOS 26.0 ,*))  {
            return @"JITLess mode is required since iOS 26. Please set it up in settings. \\nPlease go to TreeNewBee settings -> tap \\"Import Certificate from openSSS\\" / \\"Import Certificate\\"";
        }
'''
    if block not in s:
        print('  LCBootstrap.m: 未找到 iOS26 限制块（可能上游已改），跳过')
    else:
        repl = '''        // TREENB_ALLOW_JIT_IOS26: 放开上游 iOS26+ 强制 JITLess 限制。
        // 有 JIT（StikDebug）时走经典 JIT 路径；无 JIT 时下方循环仍会兜底报错。
#if 0
''' + block + '''#endif
'''
        n = s.count(block)
        s = s.replace(block, repl)
        open(p, 'w', encoding='utf-8').write(s)
        print('  LCBootstrap.m: 已注释 %d 处 iOS26+ JIT 限制' % n)
PY
fi

# A4d. LCSharedUtils launchToGuestAppWithClassicMode 重启本 App 时用
# NSUserDefaults.lcMainBundle.bundleIdentifier。但 lcMainBundle 是 C 全局，
# 只在 LiveContainerMain / LCRunGuestExtension 里赋值；宿主冷启动调用本方法时
# 两者都没进过 → lcMainBundle == nil → openApplicationWithBundleIdentifier:nil
# 内部 initWithContentsOfFile: 抛 NSInvalidArgumentException（2026-11-24 11:05 崩溃）。
# 改成优先用 [NSBundle mainBundle]（宿主 TreeNB 自己，正是要重启的目标），
# 保留上游 classicMode / SIGKILL 逻辑不变。
if [ -f "$LC/LiveContainer/LCSharedUtils.m" ]; then
  python3 - "$LC/LiveContainer/LCSharedUtils.m" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'TREENB_MAINBUNDLE_FIX' in s:
    print('  LCSharedUtils.m: mainBundle 兜底已注入（幂等）')
else:
    old = '[workspace openApplicationWithBundleIdentifier:NSUserDefaults.lcMainBundle.bundleIdentifier'
    new = ('// TREENB_MAINBUNDLE_FIX: 宿主冷启动时 lcMainBundle 尚未赋值，用 mainBundle 兜底\n'
           '    NSString *restartBundleId = NSUserDefaults.lcMainBundle.bundleIdentifier ?: NSBundle.mainBundle.bundleIdentifier;\n'
           '    [workspace openApplicationWithBundleIdentifier:restartBundleId')
    if old not in s:
        print('  LCSharedUtils.m: 未找到重启调用锚点，跳过（请人工检查）')
    else:
        s = s.replace(old, new, 1)
        open(p, 'w', encoding='utf-8').write(s)
        print('  LCSharedUtils.m: mainBundle nil 兜底已注入')
PY
fi

# A4f. 小组件在 guest 前台切换 App 时，走 TweakLoader hook → launchToGuestAppWithURL，
# 这条路写 selected 但不写 TreeNB 冷启动接管需要的新鲜度标记 TNBGuestLaunchIntentTS，
# 导致重启后被 takeOverIfGuestPending 的 15s 门拦下（ts=0）→ 退回宿主，表现为
# "点组件开哪个都是上次那个"。在 launchToGuestAppWithURL 写 selected 处补齐标记。
if [ -f "$LC/LiveContainer/LCSharedUtils.m" ]; then
  python3 - "$LC/LiveContainer/LCSharedUtils.m" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'TREENB_URL_LAUNCH_TS' in s:
    print('  LCSharedUtils.m: URL 启动新鲜度标记已注入（幂等）')
else:
    old = '''        [lcUserDefaults setObject:launchBundleId forKey:@"selected"];
        [lcUserDefaults setObject:containerFolderName forKey:@"selectedContainer"];'''
    new = '''        [lcUserDefaults setObject:launchBundleId forKey:@"selected"];
        [lcUserDefaults setObject:containerFolderName forKey:@"selectedContainer"];
        // TREENB_URL_LAUNCH_TS: guest 前台点小组件切换 App 走这条路，必须写新鲜度
        // 标记，否则重启后 TreeNB 冷启动接管门禁(ts<=0)会放弃 → 停在 openSSS。
        [lcUserDefaults setObject:@([[NSDate date] timeIntervalSince1970]) forKey:@"TNBGuestLaunchIntentTS"];
        [lcUserDefaults setBool:NO forKey:@"LCOpenSideStore"];'''
    if old not in s:
        sys.stderr.write('  LCSharedUtils.m: 未找到 URL 启动 selected 锚点，跳过（请人工检查）\n')
    else:
        s = s.replace(old, new, 1)
        open(p, 'w', encoding='utf-8').write(s)
        print('  LCSharedUtils.m: URL 启动新鲜度标记已注入')
PY
fi

# A4b. dyld_bypass_validation.h 里两个函数指针声明缺少 extern，是 C tentative
#      definition。多个 .m import 后会各自生成一份，xcodegen 工程下触发
#      "duplicate symbol '_orig_dyld_fcntl' / '_orig_dyld_mmap'"。加 extern 变纯声明。
if [ -f "$LC/LiveContainer/dyld_bypass_validation.h" ]; then
  python3 - "$LC/LiveContainer/dyld_bypass_validation.h" "$LC/LiveContainer/dyld_bypass_validation.m" <<'PY'
import sys
hp, mp = sys.argv[1], sys.argv[2]
s = open(hp, encoding='utf-8').read()
changed = False
for decl in ('int (*orig_dyld_fcntl)(int fildes, int cmd, void *param);',
             'int (*orig_dyld_mmap)(int fildes, int cmd, void *param);'):
    if decl in s and 'extern ' + decl not in s:
        s = s.replace(decl, 'extern ' + decl, 1)
        changed = True
if changed:
    open(hp, 'w', encoding='utf-8').write(s)
    print('  dyld_bypass_validation.h: orig_dyld_* 已加 extern，消除 tentative definition')

# 加 extern 后变量变成纯声明，必须有一个 .m 提供唯一真定义，否则
# 链接报 "Undefined symbols _orig_dyld_fcntl/_orig_dyld_mmap"。
m = open(mp, encoding='utf-8').read()
marker = '// TREENB: orig_dyld_* 唯一真定义'
if marker not in m:
    defs = (marker + '\n'
            'int (*orig_dyld_fcntl)(int fildes, int cmd, void *param) = 0;\n'
            'int (*orig_dyld_mmap)(int fildes, int cmd, void *param) = 0;\n')
    anchor = '#include "dyld_bypass_validation.h"'
    if anchor in m:
        m = m.replace(anchor, anchor + '\n' + defs, 1)
        open(mp, 'w', encoding='utf-8').write(m)
        print('  dyld_bypass_validation.m: 已补 orig_dyld_* 唯一真定义')
    else:
        print('  dyld_bypass_validation.m: 找不到 anchor，请人工检查')
PY
fi

# A5. SideStoreHooks.m bundle identity swizzle 屏蔽（宿主即本体，无需伪装）
if [ -f "$LC/SideStoreSupport/SideStoreHooks.m" ]; then
  python3 - "$LC/SideStoreSupport/SideStoreHooks.m" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'TREENB_SWIZZLE_DISABLED' not in s:
    s = '// TREENB_SWIZZLE_DISABLED: 宿主即 openSSS 本体，bundle identity swizzle 已无意义\n#if 0\n' + s + '\n#endif\n'
    open(p, 'w', encoding='utf-8').write(s)
    print('  SideStoreHooks.m: 已用 #if 0 屏蔽 swizzle')
else:
    print('  SideStoreHooks.m: 已屏蔽过')
PY
fi

# A6. IDevice.xcframework 必须是带 location_simulation 的自编译产物。
#     上游原始 Package.swift 就是 path: "../../../local/idevice/swift/IDevice.xcframework"
#     —— 这正是作者预期的「本地自编译」路径（注释明确写了 release 缺定位符号）。
#     build_idevice.sh 已在 prepare 阶段把带符号的 xcframework 落地到该路径。
#     这里做硬校验：既确保 path 没被改回 URL，也确保产物与四个定位符号都在。
DG_PKG="$SSS/Dependencies/minimuxer/DeviceGateway/Package.swift"
IDEF_XCF="$SSS/local/idevice/swift/IDevice.xcframework"
IDEF_LIB="$IDEF_XCF/ios-arm64/libidevice_ffi.a"
if [ -f "$DG_PKG" ]; then
  python3 - "$DG_PKG" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
# 若上游被改回 URL（例如手改），强行改回本地 path。
if 'url: "https://github.com/SideStore/idevice/releases' in s or 'checksum:' in s:
    import re
    s = re.sub(
        r'\.binaryTarget\(\s*name:\s*"IDevice"\s*,\s*url:\s*"[^"]+"\s*,\s*checksum:\s*"[^"]+"\s*\)',
        '.binaryTarget(\n            name: "IDevice",\n            path: "../../../local/idevice/swift/IDevice.xcframework"\n        )',
        s, count=1)
    open(p, 'w', encoding='utf-8').write(s)
    print('  DeviceGateway/Package.swift: IDevice 已改回本地自编译 path')
else:
    print('  DeviceGateway/Package.swift: IDevice 已是本地 path（无需改）')
PY
  grep -q 'path: "../../../local/idevice/swift/IDevice.xcframework"' "$DG_PKG" \
    || { echo "FATAL[A6]: IDevice binaryTarget 未指向本地自编译 path" >&2; exit 2; }
  # 产物存在 + 定位符号硬校验（缺一个都拒绝出包，杜绝回到假桩）
  [ -f "$IDEF_LIB" ] || { echo "FATAL[A6]: 缺少 $IDEF_LIB，请先跑 scripts/build_idevice.sh" >&2; exit 2; }
  for sym in location_simulation_new location_simulation_set \
             location_simulation_clear location_simulation_free; do
    [ "$(nm -gU "$IDEF_LIB" 2>/dev/null | grep -c "_${sym}$")" -gt 0 ] \
      || { echo "FATAL[A6]: 自编译 IDevice 缺符号 _${sym}" >&2; exit 2; }
  done
  ok "IDevice 自编译产物就位且四定位符号齐全（虚拟定位真修复）"
else
  echo "FATAL[A6]: DeviceGateway/Package.swift 缺失，无法接入 IDevice" >&2
  exit 2
fi

# A7. TreeNB 固定使用 Rust IDevice；禁止 C libimobiledevice 同时进入 Minimuxer 链接。
#     两个静态库都导出 misagent_*。C 版返回 int，Rust 版返回 IdeviceFfiError*，
#     同名符号被 C 版抢先链接后，Swift 会把 -1 当错误结构体指针并 SIGSEGV。
MM_PKG="$SSS/Dependencies/minimuxer/Package.swift"
MM_API="$SSS/Dependencies/minimuxer/Sources/MinimuxerApi.swift"
[ -f "$MM_PKG" ] || { echo "FATAL[A7]: 缺少 $MM_PKG" >&2; exit 2; }
[ -f "$MM_API" ] || { echo "FATAL[A7]: 缺少 $MM_API" >&2; exit 2; }
python3 - "$MM_PKG" "$MM_API" <<'PYA7'
import re
import sys

package_path, api_path = sys.argv[1:]
package = open(package_path, encoding='utf-8').read()
package = re.sub(
    r'^\s*\.product\(name:\s*"LibimobiledeviceGateway",\s*package:\s*"DeviceGateway"\),?\s*\n',
    '', package, flags=re.MULTILINE)
if 'github.com/mahee96/RemotePairingKit.git' not in package:
    package = package.replace(
        '        .package(path: "DeviceGateway")',
        '        .package(path: "DeviceGateway"),\n'
        '        .package(url: "https://github.com/mahee96/RemotePairingKit.git", branch: "main")',
        1
    )
if '.product(name: "OpenSSL", package: "RemotePairingKit")' not in package:
    package = package.replace(
        '                .product(name: "IdeviceGateway", package: "DeviceGateway"),',
        '                .product(name: "IdeviceGateway", package: "DeviceGateway"),\n'
        '                .product(name: "OpenSSL", package: "RemotePairingKit"),',
        1
    )
if 'github.com/mahee96/RemotePairingKit.git' not in package or '.product(name: "OpenSSL", package: "RemotePairingKit")' not in package:
    raise SystemExit('FATAL[A7]: OpenSSL direct dependency missing')
open(package_path, 'w', encoding='utf-8').write(package)

api = open(api_path, encoding='utf-8').read()
api = re.sub(r'^import LibimobiledeviceGateway\s*\n', '', api, flags=re.MULTILINE)
api = re.sub(
    r'case \.libimobiledevice:\s*return LibimobiledeviceGateway\(\)',
    'case .libimobiledevice:\n            return IdeviceGateway()', api)
open(api_path, 'w', encoding='utf-8').write(api)
PYA7
! grep -q 'LibimobiledeviceGateway' "$MM_PKG" \
  || { echo "FATAL[A7]: Minimuxer 仍链接 C libimobiledevice gateway" >&2; exit 2; }
! grep -q 'import LibimobiledeviceGateway' "$MM_API" \
  || { echo "FATAL[A7]: MinimuxerApi 仍导入 C gateway" >&2; exit 2; }
[ "$(grep -c 'case .libimobiledevice:' "$MM_API")" -eq 1 ] \
  || { echo "FATAL[A7]: GatewayBackend 分支不完整" >&2; exit 2; }
ok "A7: Minimuxer 固定使用 Rust IDevice，C/Rust misagent ABI 不再同包链接"

# ---------------------------------------------------------------------------
# B. openSSS 侧：加容器 Tab + 深链路由 + Widget 并入
# ---------------------------------------------------------------------------
log "B. openSSS 侧接入容器 Tab / 路由 / Widget"

# B1. ShellTabBarController：加容器 Tab
# 历史坑：早期用正则匹配 `profileNav]` / `self.viewControllers` 插入数组，
# 但上游真实变量是 profileNavigationController、且赋值是裸 `viewControllers = [...]`，
# 两个正则都匹配失败 → 补丁静默失效 → 打出来的包是纯 openSSS，没有容器 Tab。
# 现在改成完整多行字符串锚点精确替换，每步校验锚点存在，找不到直接报错退出（set -e），
# 绝不让"看着成功、实际没改"的情况再次发生。
SHELL="$SSS/AltStore/Shell/ShellTabBarController.swift"
if [ -f "$SHELL" ]; then
  python3 - "$SHELL" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
orig = s
changes = []

# 锚点 1：profileNavigationController 属性块之后插入容器 nav
a1 = '''    private lazy var profileNavigationController: UINavigationController = {
        makeNavigationController(rootViewController: profileViewController)
    }()
'''
prop = '''
    // TreeNB: 第四个 Tab —— 容器（LiveContainer 多开侧载）
    private lazy var containerNav: UINavigationController = {
        makeNavigationController(rootViewController: ContainerTabViewController())
    }()
'''
if 'private lazy var containerNav' not in s:
    if a1 not in s:
        sys.stderr.write('FATAL[B1]: 属性锚点未找到，上游 ShellTabBarController 结构已变\n')
        sys.exit(2)
    s = s.replace(a1, a1 + prop, 1)
    changes.append('containerNav 属性')

# 锚点 2：profileNavigationController.tabBarItem 之后插入容器 tabBarItem
a2 = '''        profileNavigationController.tabBarItem = UITabBarItem(
            title: NSLocalizedString("Me", comment: ""),
            image: UIImage(systemName: "person.crop.circle.fill"),
            tag: 2)
'''
tab = '''
        containerNav.tabBarItem = UITabBarItem(
            title: "树🌲应用",
            image: UIImage(systemName: "shippingbox.fill"),
            tag: 3)
'''
if 'containerNav.tabBarItem' not in s:
    if a2 not in s:
        sys.stderr.write('FATAL[B1]: tabBarItem 锚点未找到\n')
        sys.exit(2)
    s = s.replace(a2, a2 + tab, 1)
    changes.append('containerNav tabBarItem')

# 锚点 3：viewControllers 数组加入 containerNav（这就是之前失效的关键行）
# 用户要求：树应用放第一个 Tab；"应用"改名"侧载"并与树应用交换位置。
# 顺序：[树应用, 定位, 侧载, 我的]。guest 悬浮键退出会重启进程回宿主，
# ShellTabBarController 重建时默认 selectedIndex=0，天然落回树应用页。
a3 = '        viewControllers = [appsNavigationController, locationNavigationController, profileNavigationController]'
a3new = '        viewControllers = [containerNav, locationNavigationController, appsNavigationController, profileNavigationController]'
if a3new not in s:
    if a3 not in s:
        sys.stderr.write('FATAL[B1]: viewControllers 锚点未找到\n')
        sys.exit(2)
    s = s.replace(a3, a3new, 1)
    changes.append('viewControllers: 树应用第一 / 侧载第三')

# 锚点 3b："应用" Tab 改名"侧载"
a_apps_title = '            title: NSLocalizedString("Apps", comment: ""),'
if a_apps_title in s:
    s = s.replace(a_apps_title, '            title: "树🌲侧载",', 1)
    changes.append('Apps Tab → 侧载')

# 锚点 3c：深链切 Tab 的索引随新顺序调整
# importAppDeepLink 原 selectTab(0) 指向"应用"，现"应用"是 index 2；
# openErrorLog 原 selectTab(2) 指向"我的"，现"我的"是 index 3。
s = s.replace('''    @objc private func importAppDeepLink(_ notification: Notification)
    {
        selectTab(0)''', '''    @objc private func importAppDeepLink(_ notification: Notification)
    {
        selectTab(2) // TreeNB: 侧载页现在是 index 2''', 1)
s = s.replace('''    @objc private func openErrorLog(_ notification: Notification)
    {
        selectTab(2)''', '''    @objc private func openErrorLog(_ notification: Notification)
    {
        selectTab(3) // TreeNB: 我的页现在是 index 3''', 1)

# 锚点 3d：guest 退出/深链时显式切回树应用 Tab（index 0）。
# 重启回宿主时默认就是 0，但 iOS state restoration 或深链可能改索引，双保险。
entry_anchor = '''        NotificationCenter.default.addObserver(
            self, selector: #selector(applyAppearance),
            name: ShellTheme.appearanceDidChangeNotification, object: nil)
    }'''
entry_new = '''        NotificationCenter.default.addObserver(
            self, selector: #selector(applyAppearance),
            name: ShellTheme.appearanceDidChangeNotification, object: nil)
        // TreeNB: guest 悬浮键退出后强制回落第一个 Tab（树应用）。
        NotificationCenter.default.addObserver(
            self, selector: #selector(tnbGuestDidExit),
            name: Notification.Name("TNBGuestDidExitNotification"), object: nil)
        // TreeNB: 小组件深链/导入深链时切回树应用 Tab（index 0）。
        TNBDeepLinkRouter.installShellObserver(self, containerTabIndex: 0)
        selectedIndex = 0
    }

    @objc private func tnbGuestDidExit()
    {
        selectedIndex = 0
        for nav in viewControllers ?? [] {
            (nav as? UINavigationController)?.popToRootViewController(animated: false)
        }
    }'''
if 'tnbGuestDidExit' not in s:
    if entry_anchor not in s:
        sys.stderr.write('FATAL[B1]: guest 退出观察器锚点未找到\n')
        sys.exit(2)
    s = s.replace(entry_anchor, entry_new, 1)
    changes.append('guest 退出回落树应用 Tab')

# 锚点 4：applyTheme 里同步 tintColor（非致命）
a4 = '        profileNavigationController.navigationBar.tintColor = ShellTheme.accentColor\n'
a4new = a4 + '        containerNav.navigationBar.tintColor = ShellTheme.accentColor\n'
if 'containerNav.navigationBar.tintColor' not in s:
    if a4 in s:
        s = s.replace(a4, a4new, 1)
        changes.append('applyTheme tintColor')

if s != orig:
    open(p, 'w', encoding='utf-8').write(s)
print('  ShellTabBarController.swift: ' + ('；'.join(changes) if changes else '无需改（已幂等）'))
PY
  # 构建期铁证校验：viewControllers 必须是新顺序（树应用第一 / 侧载第三），否则直接失败
  grep -q 'viewControllers = \[containerNav, locationNavigationController, appsNavigationController, profileNavigationController\]' "$SHELL" \
    || { echo "FATAL[B1]: Tab 顺序不是树应用第一，拒绝继续构建" >&2; exit 2; }
  grep -q 'title: "树🌲侧载"' "$SHELL" \
    || { echo "FATAL[B1]: 应用 Tab 未改名侧载" >&2; exit 2; }
  grep -q 'tnbGuestDidExit' "$SHELL" \
    || { echo "FATAL[B1]: guest 退出回落观察器未注入" >&2; exit 2; }
  ok "ShellTabBarController.swift: Tab 顺序（树应用第一/侧载第三）+ 退出回落已校验"
else
  echo "FATAL[B1]: 缺少 $SHELL，无法挂载容器 Tab" >&2
  exit 2
fi

# B1b. 进程入口前移：把 guest 接管从 didFinishLaunchingWithOptions 移到 main.swift
# ---------------------------------------------------------------------------
# 根因（2026-11-24 真机 .ips 确认）：上一版在 didFinishLaunchingWithOptions 里
# 调 takeOverIfGuestPending，而那时宿主 UIApplicationMain 已创建 UIApplication
# 单例。guest 的 main() 再调一次 UIApplicationMain →
# UIApplicationInstantiateSingleton 断言 "assertion failure: Dispatch queue
# already set" → 点容器 App 闪一下回主界面，永进不去 guest。
#
# 正解：对齐上游 LiveContainer 的 main.m —— 进程唯一入口先判断 guest 待启动
# 状态，有则把进程直接交给 LiveContainerMain（它内部跑 guest 的
# UIApplicationMain，成为整个进程里唯一一次）；没有才启动宿主 openSSS。
# 因此必须移除 @UIApplicationMain（否则与 main.swift 重复入口），并删掉旧版
# 注入在 didFinishLaunching 里的热接管钩子。
APPDELEGATE="$SSS/AltStore/AppDelegate.swift"
MAINENTRY="$SSS/AltStore/main.swift"
if [ -f "$APPDELEGATE" ]; then
  python3 - "$APPDELEGATE" "$MAINENTRY" <<'PY'
import sys
app_path, main_path = sys.argv[1], sys.argv[2]
s = open(app_path, encoding='utf-8').read()
orig = s

# 1) 移除 @UIApplicationMain —— Swift 不允许它与 main.swift 顶层入口共存。
s = s.replace('@UIApplicationMain\nfinal class AppDelegate',
              '// TreeNB: @UIApplicationMain 已移除，进程入口见 main.swift\nfinal class AppDelegate', 1)

# 2) 幂等删除旧版注入在 didFinishLaunching 里的热接管钩子。
old_hook = '''        // TreeNB: guest 冷启动接管。若容器里点过某个 guest，进程在此时把主线权
        // 交给它（LiveContainerMain → invokeAppMain，正常不返回）；否则返回 NO，
        // openSSS 照常启动。必须放在所有 UI/日志初始化之前。
        if LCEngineEntry.takeOverIfGuestPending() {
            return true
        }
'''
s = s.replace(old_hook, '', 1)

if s != orig:
    open(app_path, 'w', encoding='utf-8').write(s)
    print('  AppDelegate.swift: 已移除 @UIApplicationMain 与旧热接管钩子')
else:
    print('  AppDelegate.swift: 入口改动已就位（幂等）')

# 3) 生成 main.swift —— 整个进程唯一入口。
main_src = '''//
//  main.swift
//  TreeNB —— 进程唯一入口
//
//  关键：guest 接管判定必须在 UIApplicationMain 之前。
//  上一版把接管放在 didFinishLaunchingWithOptions，那时宿主 UIApplication 单例
//  已创建，guest 的 main() 再调一次 UIApplicationMain 触发
//  "assertion failure: Dispatch queue already set" → 点容器 App 闪一下回主界面。
//  这里对齐上游 LiveContainer 的 main.m：进程进来先判断，有 guest 就把进程交给
//  LiveContainerMain（内部跑 guest 的 UIApplicationMain，进程里唯一一次），
//  没有才启动宿主 openSSS。
//
import UIKit
import Foundation
import LiveContainerShared

// ★ Widget pending 通道（兼容保留）：若历史上 App Intent 写过 pending，这里消费。
//   主路径已是 Link 深链（openssai://container-launch?bundle-name=X），点击时不会
//   写 pending，因此正常走下面的深链 → router 精确启动。takeOverIfGuestPending
//   内部有 TNBGuestLaunchIntentTS 新鲜度门，残留 selected 不会被误接管。
if let pending = TNBWidgetStore.consumePendingLaunch(), !pending.bundleName.isEmpty {
    let lcDefaults = UserDefaults.standard
    lcDefaults.set(pending.bundleName, forKey: "selected")
    if !pending.container.isEmpty {
        lcDefaults.set(pending.container, forKey: "selectedContainer")
    } else {
        lcDefaults.removeObject(forKey: "selectedContainer")
    }
    lcDefaults.removeObject(forKey: "launchAppUrlScheme")
    lcDefaults.set(false, forKey: "LCOpenSideStore")
    lcDefaults.set(Date().timeIntervalSince1970, forKey: "TNBGuestLaunchIntentTS")
    NSLog("[TreeNB] main.swift: 消费小组件 pending launch -> %@", pending.bundleName)
}

if LCEngineEntry.takeOverIfGuestPending() {
    // guest 已接管进程，正常不会返回到这里。
    exit(0)
}

// 没有待启动 guest（或 guest 启动失败已清理状态）→ 正常启动 openSSS。
// ★ 一次性迁移：老设备把 Anisette 默认值切到"本机关闭 + jk 服务器"。
//   只迁移一次（带标记），不覆盖用户之后手动改过的选择。
let tnDefaults = UserDefaults.standard
if !tnDefaults.bool(forKey: "TNBAnisetteDefaultsMigrated") {
    tnDefaults.set(false, forKey: "useOnDeviceAnisette")
    tnDefaults.set("https://mac-ani.jkcoxson.com", forKey: "menuAnisetteURL")
    tnDefaults.set(true, forKey: "TNBAnisetteDefaultsMigrated")
}
UIApplicationMain(
    CommandLine.argc,
    CommandLine.unsafeArgv,
    nil,
    NSStringFromClass(AppDelegate.self)
)
'''
try:
    existing = open(main_path, encoding='utf-8').read()
except FileNotFoundError:
    existing = ''
if existing != main_src:
    open(main_path, 'w', encoding='utf-8').write(main_src)
    print('  main.swift: 已同步进程唯一入口模板（guest 接管前移）')
else:
    print('  main.swift: 模板已同步（幂等）')
PY
  # 硬校验：@UIApplicationMain 必须移除（用行首锚点，避免匹配注释）。
  if grep -q '^@UIApplicationMain' "$APPDELEGATE"; then
    echo "FATAL[B1b]: AppDelegate.swift 仍残留 @UIApplicationMain，会与 main.swift 重复入口" >&2
    exit 2
  fi
  [ -f "$MAINENTRY" ] || { echo "FATAL[B1b]: main.swift 未生成" >&2; exit 2; }
  grep -q 'takeOverIfGuestPending' "$MAINENTRY" \
    || { echo "FATAL[B1b]: main.swift 缺少 guest 接管调用" >&2; exit 2; }
  ok "进程入口前移：main.swift 唯一 UIApplicationMain + AppDelegate 去注解，校验通过"
else
  echo "FATAL[B1b]: 缺少 $APPDELEGATE，无法前移入口" >&2
  exit 2
fi

# B1d. Anisette 默认值：本机 Anisette 默认关闭，服务器默认 jk 的 mac-ani.jkcoxson.com
# ---------------------------------------------------------------------------
# 用户诉求：本机 Anisette 开关默认关闭（用远程服务器），服务器默认选中 jkcoxson。
# registerDefaults 只对新装生效；已装设备靠 main.swift 里的一次性迁移补上。
UDALT="$SSS/AltStore/Core/Extensions/UserDefaults+AltStore.swift"
if [ -f "$UDALT" ]; then
  python3 - "$UDALT" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
orig = s
# 1) 本机 Anisette 默认关闭
s = s.replace('#keyPath(UserDefaults.useOnDeviceAnisette): true,',
              '#keyPath(UserDefaults.useOnDeviceAnisette): false,')
# 2) 默认服务器改为 jk 的 mac-ani.jkcoxson.com
s = s.replace('#keyPath(UserDefaults.menuAnisetteURL): AppConstants.Anisette.Servers.defaultServerURL,',
              '#keyPath(UserDefaults.menuAnisetteURL): "https://mac-ani.jkcoxson.com",')
if s != orig:
    open(p, 'w', encoding='utf-8').write(s)
    print('  UserDefaults+AltStore.swift: Anisette 默认值已改（本机关闭/服务器 jk）')
else:
    print('  UserDefaults+AltStore.swift: Anisette 默认值已就位（幂等）')
PY
  grep -q '#keyPath(UserDefaults.useOnDeviceAnisette): false' "$UDALT" \
    || { echo "FATAL[B1d]: 本机 Anisette 默认值未改为 false" >&2; exit 2; }
  ok "Anisette 默认值：本机 Anisette 默认关闭、服务器默认 jkcoxson，校验通过"
else
  warn "未找到 $UDALT，跳过 Anisette 默认值修改"
fi

# Pairing help stays on TreeNB's own documentation.
APPCONSTANTS="$SSS/SideStore/AppConstants.swift"
if [ -f "$APPCONSTANTS" ]; then
  python3 - "$APPCONSTANTS" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
old = 'https://docs.sidestore.io/docs/advanced/pairing-file'
new = 'https://treenb.idoer.help/help/pairing-file/'
s = s.replace(old, new)
if new not in s:
    raise SystemExit('FATAL: TreeNB pairing documentation URL missing')
open(p, 'w', encoding='utf-8').write(s)
PY
  grep -q 'https://treenb.idoer.help/help/pairing-file/' "$APPCONSTANTS" \
    || { echo "FATAL: TreeNB pairing help URL was not applied" >&2; exit 2; }
  ok "配对帮助链接已切换到 TreeNB 文档"
else
  echo "FATAL: missing $APPCONSTANTS" >&2
  exit 2
fi

# B1e. 设置 → 高级设置：加入"屏蔽 iOS 更新"入口（复用 storyboard section 富余 cell[12]）
# ---------------------------------------------------------------------------
SETTINGS="$SSS/AltStore/Settings/SettingsViewController.swift"
if [ -f "$SETTINGS" ]; then
  python3 - "$SETTINGS" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
orig = s
changes = []

# 1) enum 加 case（rawValue 自动 = 12，对应 storyboard section[9] cell[12] q7f-PG-mTr）
a1 = '        case userCustomizations     // row 11 - User Customizations\n'
if 'case osUpdateBlock' not in s:
    if a1 not in s:
        sys.stderr.write('FATAL[B1e]: AdvancedSettingsRow userCustomizations 锚点未找到\n')
        sys.exit(2)
    s = s.replace(a1, a1 + '        case osUpdateBlock          // row 12 - 屏蔽 iOS 更新 (TreeNB)\n', 1)
    changes.append('enum case')

# 2) allCases 追加 .osUpdateBlock
a2 = '''                .backupAndRestore,
                .userCustomizations
            ])'''
n2 = '''                .backupAndRestore,
                .userCustomizations,
                .osUpdateBlock
            ])'''
if '.osUpdateBlock\n            ])' not in s:
    if a2 not in s:
        sys.stderr.write('FATAL[B1e]: allCases append 锚点未找到\n')
        sys.exit(2)
    s = s.replace(a2, n2, 1)
    changes.append('allCases')

# 3) didSelect switch 加分支（在 case .refreshAttempts 前插入）
a3 = '            case .refreshAttempts: break'
n3 = '''            case .osUpdateBlock:
                let osBlockView = TNBOSUpdateBlockerView()
                let osNav = UINavigationController(rootViewController: osBlockView)
                osNav.modalPresentationStyle = .formSheet
                if #available(iOS 15.0, *) {
                    osNav.sheetPresentationController?.detents = [.large()]
                }
                self.present(osNav, animated: true)
                self.tableView.deselectRow(at: indexPath, animated: true)

            case .refreshAttempts: break'''
if 'case .osUpdateBlock:' not in s:
    if a3 not in s:
        sys.stderr.write('FATAL[B1e]: didSelect refreshAttempts 锚点未找到\n')
        sys.exit(2)
    s = s.replace(a3, n3, 1)
    changes.append('didSelect')

# 4) cellForRowAt：把 row 12 的标题改成"屏蔽 iOS 更新"（覆盖 storyboard 原标题）
a4 = '''        let cell = super.tableView(tableView, cellForRowAt: effectiveIndexPath)
        
        if Section.allCases[indexPath.section] == .account {'''
n4 = '''        let cell = super.tableView(tableView, cellForRowAt: effectiveIndexPath)

        // TreeNB: 覆盖富余 cell 的标题为"屏蔽 iOS 更新"
        if Section.allCases[indexPath.section] == .advancedSettings,
           indexPath.row < AdvancedSettingsRow.allCases.count,
           AdvancedSettingsRow.allCases[indexPath.row].rawValue == AdvancedSettingsRow.osUpdateBlock.rawValue {
            cell.textLabel?.text = "屏蔽 iOS 更新"
            cell.detailTextLabel?.text = nil
            cell.imageView?.image = UIImage(systemName: "shield.slash")
            cell.accessoryType = .disclosureIndicator
        }
        
        if Section.allCases[indexPath.section] == .account {'''
if 'AdvancedSettingsRow.allCases[indexPath.row].rawValue == AdvancedSettingsRow.osUpdateBlock.rawValue' not in s:
    if a4 not in s:
        sys.stderr.write('FATAL[B1e]: cellForRowAt 锚点未找到\n')
        sys.exit(2)
    s = s.replace(a4, n4, 1)
    changes.append('cellForRow')

if s != orig:
    open(p, 'w', encoding='utf-8').write(s)
    print('  SettingsViewController.swift: ' + '；'.join(changes))
else:
    print('  SettingsViewController.swift: 屏蔽更新入口已就位（幂等）')
PY
  grep -q 'case osUpdateBlock' "$SETTINGS" && grep -q 'TNBOSUpdateBlockerView' "$SETTINGS" \
    || { echo "FATAL[B1e]: 屏蔽更新入口注入不完整" >&2; exit 2; }
  ok "设置 → 高级设置：屏蔽 iOS 更新入口已注入并校验"
else
  warn "未找到 $SETTINGS，跳过屏蔽更新入口注入"
fi

# B1f. 「我的」Tab 的「管理」区加入"屏蔽 iOS 更新"入口（用户要的位置）
# B1e 把它藏在 Settings 的高级设置子页里，真机找不到。用户明确说"设置的管理里"，
# 对应 ProfileViewController 的 Section.manage（标题 = 管理/MANAGEMENT），
# 是最显眼、一进"我的"就能看到的位置。ManageRow 是纯代码 enum（非 storyboard），
# 加 case 后 numberOfRows 自动 +1，只需补 cell configure 与 didSelect 两个 switch。
PROFILE="$SSS/AltStore/Shell/ProfileViewController.swift"
if [ -f "$PROFILE" ]; then
  python3 - "$PROFILE" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
orig = s
changes = []

# 1) enum 加 case（rawValue 自动 = 2）
a1 = 'private enum ManageRow: Int, CaseIterable { case appearance, storage }'
n1 = 'private enum ManageRow: Int, CaseIterable { case appearance, storage, osUpdateBlock }'
if 'case appearance, storage, osUpdateBlock' not in s:
    if a1 not in s:
        sys.stderr.write('FATAL[B1f]: ManageRow enum 锚点未找到\n')
        sys.exit(2)
    s = s.replace(a1, n1, 1)
    changes.append('enum case')

# 2) cell configure：在 case .storage 块后加 case .osUpdateBlock
a2 = '''            case .storage:
                cell.configure(
                    iconSystemName: "externaldrive", iconTint: accent,
                    title: NSLocalizedString("Storage & Cleanup", comment: ""),
                    value: storageSizeText)
            case .none:'''
n2 = '''            case .storage:
                cell.configure(
                    iconSystemName: "externaldrive", iconTint: accent,
                    title: NSLocalizedString("Storage & Cleanup", comment: ""),
                    value: storageSizeText)
            case .osUpdateBlock:
                cell.configure(
                    iconSystemName: "shield.slash", iconTint: accent,
                    title: "屏蔽 iOS 更新")
            case .none:'''
if 'case .osUpdateBlock:\n                cell.configure' not in s:
    if a2 not in s:
        sys.stderr.write('FATAL[B1f]: manage cell configure 锚点未找到\n')
        sys.exit(2)
    s = s.replace(a2, n2, 1)
    changes.append('cell configure')

# 3) didSelect：在 manage switch 的 case .storage 后加 case .osUpdateBlock
a3 = '''            case .storage:
                navigationController?.pushViewController(StorageViewController(), animated: true)
            case .none:'''
n3 = '''            case .storage:
                navigationController?.pushViewController(StorageViewController(), animated: true)
            case .osUpdateBlock:
                let osBlockView = TNBOSUpdateBlockerView()
                let osNav = UINavigationController(rootViewController: osBlockView)
                osNav.modalPresentationStyle = .formSheet
                if #available(iOS 15.0, *) {
                    osNav.sheetPresentationController?.detents = [.large()]
                }
                self.present(osNav, animated: true)
            case .none:'''
if 'case .osUpdateBlock:\n                let osBlockView' not in s:
    if a3 not in s:
        sys.stderr.write('FATAL[B1f]: manage didSelect 锚点未找到\n')
        sys.exit(2)
    s = s.replace(a3, n3, 1)
    changes.append('didSelect')

if s != orig:
    open(p, 'w', encoding='utf-8').write(s)
    print('  ProfileViewController.swift: ' + '；'.join(changes))
else:
    print('  ProfileViewController.swift: 管理区屏蔽更新入口已就位（幂等）')
PY
  grep -q 'case appearance, storage, osUpdateBlock' "$PROFILE" \
    && grep -q 'let osBlockView = TNBOSUpdateBlockerView()' "$PROFILE" \
    || { echo "FATAL[B1f]: 管理区屏蔽更新入口注入不完整" >&2; exit 2; }
  ok "我的 → 管理：屏蔽 iOS 更新入口已注入并校验"
else
  warn "未找到 $PROFILE，跳过管理区屏蔽更新入口注入"
fi

# B1g. 品牌归一：关于页 openSSS → 🌲TreeNewBee Ⅱ / TreeNB Ⅱ
# 用户要求：关于里产品名改 TreeNewBee Ⅱ，标题简写 TreeNB Ⅱ，中文用🌲树应用。
# 直接改 Swift 源码字面量（绕过本地化 key），幂等。
ABOUT="$SSS/AltStore/Shell/AboutViewController.swift"
APPSVC="$SSS/AltStore/Shell/AppsViewController.swift"
if [ -f "$ABOUT" ]; then
  python3 - "$ABOUT" "$PROFILE" "$APPSVC" <<'PY'
import sys
about_path, profile_path, apps_path = sys.argv[1], sys.argv[2], sys.argv[3]

def patch(path, reps, marker):
    try:
        s = open(path, encoding='utf-8').read()
    except FileNotFoundError:
        return False
    o = s
    for a, b in reps:
        s = s.replace(a, b)
    if s != o:
        open(path, 'w', encoding='utf-8').write(s)
    return marker in s

patch(about_path, [
    ('nameLabel.text = "openSSS"', 'nameLabel.text = "🌲TreeNewBee Ⅱ"'),
    ('title = NSLocalizedString("About openSSS", comment: "")',
     'title = "关于 TreeNB Ⅱ"'),
    ('NSLocalizedString("openSSS is free and open-source software (AGPLv3). It is a fork of SideStore, built on AltStore by Riley Testut and the SideStore contributors.", comment: "")',
     '"🌲树应用（TreeNB Ⅱ）基于 openSSS / LiveContainer 整合，openSSS 遵循 AGPLv3 开源协议。"'),
], '🌲TreeNewBee Ⅱ')

patch(profile_path, [
    ('title: NSLocalizedString("About openSSS", comment: ""),',
     'title: "关于 TreeNB Ⅱ",'),
    # "我的"页帮助与支持区的"支持 openSSS" → 支持与动力
    ('title: NSLocalizedString("Support openSSS", comment: ""))',
     'title: "支持与动力")'),
    # 过期提醒通知里的 openSSS 品牌
    ('content.title = "openSSS"', 'content.title = "TreeNB Ⅱ"'),
], '关于 TreeNB Ⅱ')

# 应用页大标题 "openSSS" → "🌲TreeNB Ⅱ"（用户要求全 App 品牌统一）
patch(apps_path, [
    ('navigationItem.title = "openSSS"', 'navigationItem.title = "🌲TreeNB Ⅱ"'),
], '🌲TreeNB Ⅱ')
print('  品牌归一：关于页 / 应用页 / 支持入口 → TreeNB Ⅱ 已注入（幂等）')
PY
  grep -q '🌲TreeNewBee Ⅱ' "$ABOUT" \
    || { echo "FATAL[B1g]: 关于页品牌归一失败" >&2; exit 2; }
  grep -q 'navigationItem.title = "🌲TreeNB Ⅱ"' "$APPSVC" \
    || { echo "FATAL[B1g]: 应用页大标题品牌归一失败" >&2; exit 2; }
  grep -q 'title: "支持与动力"' "$PROFILE" \
    || { echo "FATAL[B1g]: 支持入口文案失败" >&2; exit 2; }
  ok "品牌归一：关于页 / 应用页 / 支持入口 → TreeNB Ⅱ 已校验"
else
  warn "未找到 $ABOUT，跳过关于页品牌归一"
fi

# B1g2. 界面文案品牌归一（本地化 .strings / .storyboard）
# 背景：B1g 只改了 Swift 代码里的字符串字面量，storyboard 与 .strings 里的
#       "欢迎使用 openSSS。" 等文案原样显示（真机登录页截图可见）。
#       upstream 由 prepare_dependencies.sh 每次重拉且被 gitignore，必须在此持久修补。
# 原则：只改「产品自称」的可界面文案；致谢/版权/License 里的 openSSS 一律保留。
AUTH_STRINGS="$SSS/AltStore/zh-Hans.lproj/Authentication.strings"
AUTH_STORY="$SSS/AltStore/Authentication/Authentication.storyboard"
LOCAL_STRINGS="$SSS/AltStore/zh-Hans.lproj/Localizable.strings"
SHELL_AUTH_SWIFT="$SSS/AltStore/Shell/ShellAuthenticationViewController.swift"
if [ -f "$AUTH_STRINGS" ] || [ -f "$AUTH_STORY" ] || [ -f "$LOCAL_STRINGS" ] || [ -f "$SHELL_AUTH_SWIFT" ]; then
  python3 - "$AUTH_STRINGS" "$AUTH_STORY" "$LOCAL_STRINGS" "$SHELL_AUTH_SWIFT" <<'PY'
import sys
auth_strings, auth_story, local_strings, shell_auth_swift = sys.argv[1:5]

# 产品自称 → 🌲树应用。仅限引导/登录/VPN/重签等界面可见文案。
# 注意：不替换致谢、版权、"openSSS Team"、GitHub 链接、"Stand with openSSS" 等。
reps = [
    ('欢迎使用 openSSS。', '欢迎使用 🌲树应用。'),
    ('欢迎使用 openSSS', '欢迎使用 🌲树应用'),
    ('Welcome to openSSS.', 'Welcome to 🌲TreeNB.'),
    ('Welcome to openSSS', 'Welcome to 🌲TreeNB'),
    ('启用 LocalDevVPN，随时随地使用 openSSS。', '启用 LocalDevVPN，随时随地使用 🌲树应用。'),
    ('重签 openSSS', '重签 🌲树应用'),
    ('让 openSSS 在你的设备后台保持运行。', '让 🌲树应用 在你的设备后台保持运行。'),
    ('连接 openSSS VPN 后，应用会在后台自动刷新！', '连接 🌲树应用 VPN 后，应用会在后台自动刷新！'),
    ('直接从 openSSS 浏览并下载应用。', '直接从 🌲树应用 浏览并下载应用。'),
    ('启动 openSSS', '启动 🌲树应用'),
]
changed = []
for path in (auth_strings, auth_story, local_strings, shell_auth_swift):
    try:
        s = open(path, encoding='utf-8').read()
    except FileNotFoundError:
        continue
    o = s
    for a, b in reps:
        s = s.replace(a, b)
    if s != o:
        open(path, 'w', encoding='utf-8').write(s)
        changed.append(path.split('/')[-1])
print('  界面文案品牌归一：' + ('、'.join(changed) if changed else '无需改动'))
PY
  # 校验：登录页大标题必须已是 TreeNB 品牌，且不得残留旧文案。
  # 真机反馈「Welcome to openSSS.」英文源自 ShellAuthenticationViewController 的
  # NSLocalizedString key（.strings 只改 value 无效），故 Swift 源码 key 也必须归一。
  if grep -q '欢迎使用 openSSS。' "$AUTH_STRINGS" 2>/dev/null \
     || grep -q '欢迎使用 openSSS。' "$AUTH_STORY" 2>/dev/null \
     || grep -q 'Welcome to openSSS' "$SHELL_AUTH_SWIFT" 2>/dev/null \
     || grep -q '"Welcome to openSSS' "$LOCAL_STRINGS" 2>/dev/null; then
    echo "FATAL[B1g2]: 登录页仍残留 openSSS 品牌文案" >&2
    exit 2
  fi
  if grep -q 'EI2-V3-zQZ.text" = "欢迎使用 🌲树应用。' "$AUTH_STRINGS" 2>/dev/null \
     || grep -q 'text="欢迎使用 🌲树应用。"' "$AUTH_STORY" 2>/dev/null; then
    ok "界面文案品牌归一：登录页 / 引导页 openSSS → 🌲树应用 已校验（致谢保留上游）"
  else
    warn "界面文案品牌归一：未找到预期的登录页文案，请人工复核"
  fi
fi


# B1g5a（已移除，2026-11-27 11:44）。
#   真机对照：0419 包（本段尚未引入）完全全屏，0828 起每次都会上下各 15.5% 黑边。
#   历史补丁 tnbForceFullScreen 把 SceneDelegate 所有 window/root view 的 frame
#   强行写成 scene.screen.bounds，正是把界面框进非全屏尺寸的可疑来源。
#   整合版恢复 0419 行为：不再注入任何 window/root frame 强制代码。
#   （保留 B1j 防闪退、B1k 仅文案归一、玻璃 v3。）

# B1g5~B1g9（已移除，2026-11-27 12:25）。
#   真机对照：只有 0419（这些遮罩/启动屏补丁尚未引入）是全屏且能正常进主界面。
#   0419 之后新增的 TNBFlickerGuard / TreeLaunchOverlay 启动遮罩，都会往场景里
#   插入非全屏 window/快照层；相关源码现已删除，禁止重新引入。
#   本整合版回退到 0419 的窗口/启动屏行为，只保留玻璃 v3 与 B1j 防闪退。

# B1g4. 闪屏治本：ShellTheme.applyAppearance(to:) 原本每次都无条件写
#       window.overrideUserInterfaceStyle，即使值没变也会触发整棵视图树的 trait 刷新/重绘，
#       从后台切回前台时肉眼可见「闪一下」。改成只在值真的变化时赋值（幂等短路）。
THEME_SWIFT="$SSS/AltStore/Shell/ShellTheme.swift"
if [ -f "$THEME_SWIFT" ]; then
  python3 - "$THEME_SWIFT" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
o = s
old = '''    static func applyAppearance(to window: UIWindow?)
    {
        switch appearance
        {
        case .system: window?.overrideUserInterfaceStyle = .unspecified
        case .light: window?.overrideUserInterfaceStyle = .light
        case .dark: window?.overrideUserInterfaceStyle = .dark
        }
    }'''
new = '''    static func applyAppearance(to window: UIWindow?)
    {
        guard let window = window else { return }
        let target: UIUserInterfaceStyle
        switch appearance
        {
        case .system: target = .unspecified
        case .light: target = .light
        case .dark: target = .dark
        }
        // Only assign when the value actually changes: writing the same
        // overrideUserInterfaceStyle still forces a full traitCollection
        // rebuild of the window's view tree, which shows up as a visible
        // flash when returning to the foreground (TreeNB anti-flicker).
        if window.overrideUserInterfaceStyle != target {
            window.overrideUserInterfaceStyle = target
        }
    }'''
if old in s:
    s = s.replace(old, new)
if s != o:
    open(p, 'w', encoding='utf-8').write(s)
    print('  ShellTheme.swift: applyAppearance 改为幂等短路（消除切前台重绘闪屏）')
else:
    print('  ShellTheme.swift: applyAppearance 已是幂等版（幂等）')
PY
  grep -q 'Only assign when the value actually changes' "$THEME_SWIFT" \
    || { echo "FATAL[B1g4]: 主题幂等短路注入失败" >&2; exit 2; }
  ok "闪屏治本：主题应用改为幂等，避免无变化的 trait 重绘"
fi

# B1g3. 来源加载提示：上游 Toast 的 detailText 传 nil，用户只看到「部分来源无法加载」
#       却不知道是哪个/为什么。改为显示错误摘要，并把文案改得更可操作（点击查看）。
LAUNCHVC="$SSS/AltStore/LaunchViewController.swift"
if [ -f "$LAUNCHVC" ]; then
  python3 - "$LAUNCHVC" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
o = s
# detailText 用已经算好的 errorDesc（截断，避免 Toast 过长）。
s = s.replace(
    'let toastView = ToastView(text: NSLocalizedString("Some sources were unable to load", comment: ""), detailText: nil)',
    'let shortDetail = String(errorDesc.prefix(80))\n            let toastView = ToastView(text: NSLocalizedString("Some sources were unable to load", comment: ""), detailText: shortDetail)')
if s != o:
    open(p, 'w', encoding='utf-8').write(s)
    print('  LaunchViewController.swift: 来源加载失败 Toast 已补充错误摘要')
else:
    print('  LaunchViewController.swift: 来源 Toast 已是补充版（幂等）')
PY
  grep -q 'detailText: shortDetail' "$LAUNCHVC" \
    || { echo "FATAL[B1g3]: 来源 Toast 补充失败" >&2; exit 2; }
  ok "来源加载提示：已补充错误摘要（点击 Toast 仍可进入来源页）"
fi

# 对应的中文文案：明确告知「点击查看」。
SRC_STRINGS="$SSS/AltStore/zh-Hans.lproj/Localizable.strings"
if [ -f "$SRC_STRINGS" ]; then
  python3 - "$SRC_STRINGS" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
o = s
s = s.replace('"Some sources were unable to load" = "部分来源无法加载";',
              '"Some sources were unable to load" = "部分来源无法加载（点击查看）";')
if s != o:
    open(p, 'w', encoding='utf-8').write(s)
    print('  来源 Toast 文案已补充「点击查看」')
PY
fi

# B1h. 虚拟定位：自 A6 起 IDevice 用带 location_simulation 的自编译产物，
#     定位链路是真实现（DVT 直连 / Mac 助手），不再需要降级提示。
#     幂等清理：若上游/历史构建残留了旧版「暂不可用」文案，还原成原文案。
LOCVIEW="$SSS/AltStore/Shell/LocationSimulationViewController.swift"
if [ -f "$LOCVIEW" ]; then
  python3 - "$LOCVIEW" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
o = s
s = s.replace(
    'ToastView(text: "本机虚拟定位暂不可用（精简版缺少定位驱动）",',
    'ToastView(text: NSLocalizedString("Location simulation started", comment: ""),')
s = s.replace(
    'return "当前为精简单包，内置定位驱动未编译位置模拟功能，本机虚拟定位暂不可用。可配置 Mac 定位助手地址走局域网方案。"',
    'return NSLocalizedString("The simulated location is delivered by the on-device direct connection (Apple\'s DVT developer service) or by the location-helper on your Mac, and applies system-wide. Stop and restore the real location when you are done.", comment: "")')
if s != o:
    open(p, 'w', encoding='utf-8').write(s)
    print('  LocationSimulationViewController.swift: 已还原真实定位文案')
else:
    print('  LocationSimulationViewController.swift: 定位文案正常（无需改）')
PY
  if grep -q '本机虚拟定位暂不可用' "$LOCVIEW"; then
    echo "FATAL[B1h]: 仍残留虚拟定位降级文案" >&2
    exit 2
  fi
  ok "虚拟定位文案已校验（真实定位链路）"
else
  warn "未找到 $LOCVIEW，跳过虚拟定位文案检查"
fi

# B1i. 定位状态文案修正：connected 只表示 DVT 会话是否存在，不表示设备链路断开。
#      首次进入页面尚未开始模拟时 connected == false，旧代码显示「连接失败」，
#      把「未开始」误报成故障。这里统一改为「未开始」。
if [ -f "$LOCVIEW" ]; then
  python3 - "$LOCVIEW" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
old = '''        if !status.connected
        {
            return NSLocalizedString("Connection Failed", comment: "")
        }
        return NSLocalizedString("Not Started", comment: "")'''
new = '''        // connected 只表示本地 DVT 定位会话是否存在（未开始 / 已停止时为 false），
        // 不代表设备链路断开；旧文案把空闲状态误报成「连接失败」。
        return NSLocalizedString("Not Started", comment: "")'''
if old in s:
    s = s.replace(old, new)
    open(p, 'w', encoding='utf-8').write(s)
    print('  定位状态文案：空闲不再误报「连接失败」')
elif '旧文案把空闲状态误报成' in s:
    print('  定位状态文案已是新版本（无需改）')
else:
    raise SystemExit('FATAL[B1i]: 未定位到 statusText 的 Connection Failed 分支')
PY
  grep -q '旧文案把空闲状态误报成' "$LOCVIEW" \
    || { echo "FATAL[B1i]: 定位状态文案修正失败" >&2; exit 2; }
  ok "定位空闲状态文案已校验（未开始，不再误报连接失败）"
fi

# B1j. 启动期强制设备往返 → 延后到用时（修 LocalDevVPN 开着时"打开就闪退"）
# ---------------------------------------------------------------------------
# 真机 .ips（2026-11-27 09:05:36，UUID F92EDE3F… 与 0836 包一致）证据：
#   EXC_BAD_ACCESS / SIGSEGV，fault addr 0xfffffffffffffff0，栈顶 _platform_strlen，
#   崩溃队列 com.apple.root.default-qos（= Task.detached 启动序列），
#   调用帧 1203万~1709万偏移落在 DeviceGatewayAPI(Minimuxer Swift FFI)+Rust 静态库段。
# 机理：AppBootManager.startMinimuxer() 启动期调 fetchUDID(forceLive: true)，
#   强制真实设备往返。LocalDevVPN 开着 → 10.7.0.1/32 路由生效 → minimuxer 进入
#   localVPN 隧道枚举/DVT 握手路径，从 Swift/Rust FFI 读到跨线程的 nil String →
#   strlen(NULL) → 崩。VPN 关着时该路径走 notReachable 被 do/catch 兜住 → 不崩。
# 修法：启动期的这次 UDID 在线校验改成 no-op（配对文件存在即视为已配对）。真实的
#   设备在线校验并未丢失——它推迟到用户首次用定位/签名时，走
#   ensureMinimuxerReady() → isReady(withNetworkCheck) 完整检查。这样启动完全不
#   触发强制设备往返，VPN 常开也能正常打开 App，功能保留。
BOOTMGR="$SSS/SideStore/AppBootManager.swift"
if [ -f "$BOOTMGR" ]; then
  python3 - "$BOOTMGR" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()

old = '''        // Validate the pairing by trying to fetch the UDID
        do {
            debugLog("[AppBootManager] startMinimuxer(): Minimuxer fetchUDID() based connection starting...")
            let deviceUDID = try await fetchUDID(forceLive: true)
            debugLog("[AppBootManager] startMinimuxer(): Minimuxer fetchUDID() based connection test SUCCEEDED. UDID: \\(deviceUDID)")
            self.needsPairingPrompt = false
        } catch {'''
new = '''        // TreeNB[B1j]: 启动期不做强制设备往返。LocalDevVPN 开着时，
        // fetchUDID(forceLive:true) 会进入 minimuxer FFI 的 nil String → strlen(NULL)
        // → SIGSEGV（真机 .ips 2026-11-27 09:05 已确认）。
        // 这里整个校验块改成 no-op：配对文件存在即视为已配对。真实的设备在线校验
        // 延后到用户首次用定位/签名时，走 ensureMinimuxerReady() → isReady(withNetworkCheck)。
        do {
            debugLog("[AppBootManager] startMinimuxer(): TreeNB skip boot-time live UDID check (defer to first use)")
            self.needsPairingPrompt = false
        } catch {'''

if old in s:
    s = s.replace(old, new, 1)
    open(p, 'w', encoding='utf-8').write(s)
    print('  AppBootManager.swift: 启动期强制设备校验改为 no-op（在线校验延后到用时）')
elif 'TreeNB[B1j]' in s:
    print('  AppBootManager.swift: B1j 已就位（幂等）')
else:
    raise SystemExit('FATAL[B1j]: 未定位到启动期 fetchUDID(forceLive: true) 锚点')
PY
  grep -q 'TreeNB\[B1j\]' "$BOOTMGR" \
    || { echo "FATAL[B1j]: 启动期设备往返修复未写入" >&2; exit 2; }
  ok "启动期设备往返修复已校验（缓存优先，VPN 常开不触发 FFI 强制往返）"
else
  echo "FATAL[B1j]: 缺少 $BOOTMGR，无法修复启动期设备往返" >&2
  exit 2
fi

# B1n. FFI 野指针防御 —— 修 LocalDevVPN 开启后「能操作几下才闪退」
# ---------------------------------------------------------------------------
# 真机 .ips（2026-11-27 09:05:36，slice_uuid F92EDE3F… 与 0836 包一致）：
#   EXC_BAD_ACCESS / SIGSEGV，KERN_INVALID_ADDRESS at 0xfffffffffffffff0 (-16)，
#   栈顶 libsystem_platform _platform_strlen + 4，
#   崩溃队列 com.apple.root.default-qos（= FFIDispatcher 的 DispatchQueue.global().async）。
# 反汇编 0836 主二进制（UUID 精确匹配）定位：
#   0x100e647cc 是 strlen 包装（mov x19,x0 → bl strlen → add x1,x0,#1），
#   frame2 0x100ed2818 第一条指令就 bl 到它；frame4 起落在 DeviceGatewayAPI Swift 段。
#   → FFI 返回的 C 字符串指针是野指针 -16；Swift `if let` 只能拦 nil，
#     拦不住 -16，String(cString:) 直接 strlen → 崩；随后的 free(ptr) 同样会崩。
# 为什么 B1j 不够（本次真机反馈「不是马上闪退，能操作几下」）：
#   B1j 只 no-op 了 AppBootManager:79 启动期那次 fetchUDID(forceLive:true)。
#   但 MinimuxerImpl.isReady():195 内部自己还会 fetchUDID()，所有运行期操作
#   （我的应用 onAppear / 健康检查 / 连接配置保存 / 后台刷新）经
#   ensureMinimuxerReady → isReady 都会走到；VPN 开着时 utun + 10.7.0.1 前置
#   检查全过才到 :195，VPN 关着则提前 .noVPN 返回 —— 这就是「开 VPN 操作几下
#   才崩、关 VPN 不崩」的原因。
# 修法（治本 / 不动流程 / 不动 UI）：在 IdeviceGateway + LibimobiledeviceGateway
#   注入 tnbSafeCString / tnbSafeUTF8 / tnbFree，对所有 FFI 返回指针先做用户态
#   地址合法性校验（拦 NULL 与 0xFFFFFFFF… 高位垃圾地址），合法指针原样走
#   String(cString:) 与 free()。功能完全保留。
#   ★ 玻璃 v3 与 0419 全屏启动链一行不动。
IDVG="$SSS/Dependencies/minimuxer/DeviceGateway/idevice/IdeviceGateway.swift"
LIBG="$SSS/Dependencies/minimuxer/DeviceGateway/libimobiledevice/LibimobiledeviceGateway.swift"
for GW in "$IDVG" "$LIBG"; do
  [ -f "$GW" ] || { echo "FATAL[B1n]: 缺少 $GW" >&2; exit 2; }
done
python3 - "$IDVG" "$LIBG" <<'PYB1N'
import sys, re

helper = r'''

// ===== TreeNB[B1n] FFI 野指针防御（修 LocalDevVPN 延迟闪退）=====
// 真机 .ips: strlen 收到 0xfffffffffffffff0 (-16) → SIGSEGV。
// Rust FFI 跨线程返回的 C 字符串指针可能是野指针；Swift `if let` 只能拦 nil，
// 拦不住 -16。这里统一做用户态地址校验后再交给 String(cString:) / free()。
@inline(__always)
private func tnbPtrOK<T>(_ p: UnsafePointer<T>?) -> Bool {
    guard let p = p else { return false }
    let a = UInt(bitPattern: p)
    guard a > 0x1000 && a < 0x0000_8000_0000_0000 else {
        NSLog("[TreeNB] TNB_FFI_GUARD_V2 rejected invalid C string pointer \(a)")
        return false
    }
    // TreeNB[B1err]: 拦截“错误码被当成指针”的伪指针。
    // 2026-11-28 的 .ips 证明 err == 0xffffffff，随后读取错误结构体 message 字段崩溃；
    // 根因是 C misagent_install 返回 int -1，被按 Rust IdeviceFfiError* 解读。
    // A7 已断开 C/Rust 同名链接，这里继续拒绝低地址与高位哨兵指针。
    let low32 = UInt32(truncatingIfNeeded: a)
    guard low32 >= 0x1000 else {
        NSLog("[TreeNB] TNB_FFI_GUARD_V2 rejected enum-like pointer \(a)")
        return false
    }
    return true
}
@inline(__always)
private func tnbPtrOK<T>(_ p: UnsafeMutablePointer<T>?) -> Bool {
    guard let p = p else { return false }
    let a = UInt(bitPattern: p)
    guard a > 0x1000 && a < 0x0000_8000_0000_0000 else {
        NSLog("[TreeNB] TNB_FFI_GUARD_V2 rejected invalid C string pointer \(a)")
        return false
    }
    // TreeNB[B1err]: 同上，拒绝低地址与高位哨兵。
    let low32 = UInt32(truncatingIfNeeded: a)
    guard low32 >= 0x1000 else {
        NSLog("[TreeNB] TNB_FFI_GUARD_V2 rejected enum-like pointer \(a)")
        return false
    }
    return true
}
@inline(__always)
private func tnbSafeCString(_ p: UnsafePointer<CChar>?) -> String {
    guard tnbPtrOK(p) else { return "" }
    return String(cString: p!)
}
@inline(__always)
private func tnbSafeCString(_ p: UnsafeMutablePointer<CChar>?) -> String {
    guard tnbPtrOK(p) else { return "" }
    return String(cString: p!)
}
@inline(__always)
private func tnbSafeCString(_ buf: [CChar]) -> String {
    return buf.withUnsafeBufferPointer { tnbSafeCString($0.baseAddress) }
}
@inline(__always)
private func tnbSafeUTF8(_ p: UnsafePointer<CChar>?) -> String? {
    guard tnbPtrOK(p) else { return nil }
    return String(validatingUTF8: p!)
}
@inline(__always)
private func tnbSafeUTF8(_ p: UnsafeMutablePointer<CChar>?) -> String? {
    guard tnbPtrOK(p) else { return nil }
    return String(validatingUTF8: p!)
}
@inline(__always)
private func tnbSafeUTF8(_ buf: [CChar]) -> String? {
    return buf.withUnsafeBufferPointer { tnbSafeUTF8($0.baseAddress) }
}
@inline(__always)
private func tnbFree<T>(_ p: UnsafeMutablePointer<T>?) {
    guard let q = p, tnbPtrOK(p) else { return }
    free(UnsafeMutableRawPointer(q))
}
// installation_proxy_get_apps 的 outResult 是 UnsafeMutableRawPointer?，
// 泛型版无法推导 T，必须单独重载（CI 45951137700 编译错误已验证）。
@inline(__always)
private func tnbFree(_ p: UnsafeMutableRawPointer?) {
    guard let q = p else { return }
    let a = UInt(bitPattern: q)
    guard a > 0x1000 && a < 0x0000_8000_0000_0000 else {
        NSLog("[TreeNB] TNB_FFI_GUARD_V1 rejected invalid raw pointer \(a)")
        return
    }
    free(q)
}
// ===== /TreeNB[B1n] =====
'''

def convert(src, prefix, replacement):
    out, i = [], 0
    while True:
        j = src.find(prefix, i)
        if j < 0:
            out.append(src[i:]); break
        out.append(src[i:j])
        k, depth = j + len(prefix), 1
        while k < len(src) and depth:
            if src[k] == '(': depth += 1
            elif src[k] == ')': depth -= 1
            k += 1
        expr = src[j + len(prefix):k - 1]
        out.append(replacement + '(' + expr + ')')
        i = k
    return ''.join(out)

for path in sys.argv[1:]:
    s = open(path, encoding='utf-8').read()
    if 'TreeNB[B1n]' in s:
        print('  B1n already present:', path.split('/')[-1]); continue
    n_cstr = s.count('String(cString: ')
    n_utf8 = s.count('String(validatingUTF8: ')
    n_free = len(re.findall(r'(?<![A-Za-z0-9_])free\(', s))
    s = convert(s, 'String(cString: ', 'tnbSafeCString')
    s = convert(s, 'String(validatingUTF8: ', 'tnbSafeUTF8')
    s = re.sub(r'(?<![A-Za-z0-9_])free\(', 'tnbFree(', s)
    s = s.rstrip() + '\n' + helper
    open(path, 'w', encoding='utf-8').write(s)
    print('  B1n patched %s: cString=%d validatingUTF8=%d free=%d'
          % (path.split('/')[-1], n_cstr, n_utf8, n_free))
PYB1N
for GW in "$IDVG" "$LIBG"; do
  grep -q 'tnbSafeCString' "$GW" || { echo "FATAL[B1n]: $GW 未注入安全转换" >&2; exit 2; }
  grep -q 'tnbPtrOK' "$GW"      || { echo "FATAL[B1n]: $GW 未注入指针校验" >&2; exit 2; }
  grep -q 'tnbFree' "$GW"       || { echo "FATAL[B1n]: $GW 未注入安全释放" >&2; exit 2; }
done
# helper 自身每个文件含 2 处 String(cString: p!)（那是校验通过后的最终安全转换），
# 两个文件合计允许 4 处；超过即说明有业务调用没被替换。
CSTR_LEFT=$(grep -cE 'String\(cString: ' "$IDVG" "$LIBG" | awk -F: '{s+=$2} END{print s+0}')
[ "$CSTR_LEFT" -le 4 ] || { echo "FATAL[B1n]: 仍有 $CSTR_LEFT 处未保护的 String(cString:)" >&2; exit 2; }
ok "B1n: FFI 野指针防御已注入（String(cString:)/validatingUTF8/free 全量保护）"

# B1err. IdeviceFfiError 结构体入口防护 —— 修描述文件安装时 err=-1 的 SIGSEGV。
#     A7 消除 C/Rust misagent ABI 冲突；本层额外保证任何 FFI 错误返回 -1/野指针时，
#     只生成 Swift 错误，不再解引用或把它交给 idevice_error_free。
python3 - "$IDVG" <<'PYB1ERR'
import re
import sys

path = sys.argv[1]
s = open(path, encoding='utf-8').read()

def replace_function(source, name, replacement):
    pattern = rf'(?m)^    private func {name}\b[\s\S]*?^    \}}\n'
    replaced, count = re.subn(pattern, replacement, source, count=1)
    if count != 1:
        raise SystemExit(f'FATAL[B1err]: {name} function anchor missing in {path}')
    return replaced

if '// ===== TreeNB[B1err] IdeviceFfiError 入口校验 =====' not in s:
    s = replace_function(s, 'safeFreeError', '''    private func safeFreeError(_ err: UnsafeMutablePointer<IdeviceFfiError>?) {
        guard let err, tnbPtrOK(err) else { return }
        idevice_error_free(err)
    }
''')
    s = replace_function(s, 'getErrorMessage', '''    private func getErrorMessage(from err: UnsafeMutablePointer<IdeviceFfiError>) -> String {
        let snapshot = tnbReadFFIError(err)
        if let msgPtr = snapshot.message {
            let message = tnbSafeCString(msgPtr).cleanedErrorFormatting
            if !message.isEmpty { return message }
        }
        return "Error code \\(snapshot.code)"
    }
''')
    s = re.sub(r'\b([A-Za-z_][A-Za-z0-9_]*Err|\berr)\.pointee\b', r'tnbReadFFIError(\1)', s)
    s = re.sub(r'(?<![A-Za-z0-9_])idevice_error_free\(', 'safeFreeError(', s)
    s = replace_function(s, 'safeFreeError', '''    private func safeFreeError(_ err: UnsafeMutablePointer<IdeviceFfiError>?) {
        guard let err, tnbPtrOK(err) else { return }
        idevice_error_free(err)
    }
''')
    if re.search(r'\b([A-Za-z_][A-Za-z0-9_]*Err|\berr)\.pointee\b', s):
        raise SystemExit('FATAL[B1err]: direct IdeviceFfiError dereference remains')
    helper = r'''

// ===== TreeNB[B1err] IdeviceFfiError 入口校验 =====
private struct TNBFFIErrorSnapshot {
    let code: Int32
    let sub_code: Int32
    let message: UnsafePointer<CChar>?
}

@inline(__always)
private func tnbReadFFIError(
    _ err: UnsafeMutablePointer<IdeviceFfiError>?
) -> TNBFFIErrorSnapshot {
    guard let err, tnbPtrOK(err) else {
        NSLog("[TreeNB] TNB_FFI_GUARD_B1ERR rejected invalid IdeviceFfiError pointer")
        return TNBFFIErrorSnapshot(code: -1, sub_code: 0, message: nil)
    }
    return TNBFFIErrorSnapshot(
        code: err.pointee.code,
        sub_code: err.pointee.sub_code,
        message: err.pointee.message
    )
}
// ===== /TreeNB[B1err] =====
'''
    s = s.rstrip() + '\n' + helper
    open(path, 'w', encoding='utf-8').write(s)

s = open(path, encoding='utf-8').read()
if re.search(r'\b[A-Za-z_][A-Za-z0-9_]*Err\.pointee\b', s):
    raise SystemExit('FATAL[B1err]: direct IdeviceFfiError dereference remains')
if len(re.findall(r'(?<![A-Za-z0-9_])idevice_error_free\(', s)) != 1:
    raise SystemExit('FATAL[B1err]: idevice_error_free must exist only inside guarded safeFreeError')
PYB1ERR
grep -q 'tnbReadFFIError' "$IDVG" \
  || { echo "FATAL[B1err]: 错误结构体快照未注入" >&2; exit 2; }
grep -q 'tnbPtrOK(err)' "$IDVG" \
  || { echo "FATAL[B1err]: 错误结构体释放未校验" >&2; exit 2; }
ok "B1err: 所有 IdeviceFfiError 读取与释放均先校验结构体指针"

# B1diag. 主包侧载管线错误写入独立诊断日志。LoggedError 是安装/重签/刷新等
# 操作的最终错误落点，覆盖 OperationError 8 与描述文件安装失败；容器 Bridge 的
# guest 日志继续负责启动、冷接管和容器内部错误。两条链路使用不同文件和轮换状态。
LOGGED_ERROR="$SSS/AltStore/Core/Model/LoggedError.swift"
[ -f "$LOGGED_ERROR" ] || { echo "FATAL[B1diag]: 缺少 $LOGGED_ERROR" >&2; exit 2; }
python3 - "$LOGGED_ERROR" <<'PYB1DIAG'
import sys

path = sys.argv[1]
s = open(path, encoding='utf-8').read()
if 'import LiveContainerShared' not in s:
    if 'import CoreData\n' not in s:
        raise SystemExit('FATAL[B1diag]: CoreData import anchor missing')
    s = s.replace('import CoreData\n', 'import CoreData\nimport LiveContainerShared\n', 1)
anchor = '        let nsError = error as NSError\n'
if anchor not in s:
    raise SystemExit('FATAL[B1diag]: NSError conversion anchor missing')
injection = '''        let nsError = error as NSError
        let diagnosticStage = "sideload.\\(operation?.rawValue ?? "unknown")"
        LCEngineEntry.recordSideloadDiagnostic(
            diagnosticStage,
            detail: String(format: "app=%@ bundle=%@ domain=%@ code=%ld — %@",
                          app.name, app.bundleIdentifier, nsError.domain, nsError.code,
                          nsError.localizedDescription)
        )
'''
if 'TreeNB[B1diag]' not in s:
    if anchor not in s:
        raise SystemExit('FATAL[B1diag]: diagnostic hook already marked but NSError anchor missing')
    s = s.replace(anchor, injection, 1)
    s = s.replace('        self.date = date\n',
                  '        // TreeNB[B1diag]: side-load failures use their own exportable log.\n        self.date = date\n', 1)
open(path, 'w', encoding='utf-8').write(s)
if s.count('LCEngineEntry.recordSideloadDiagnostic(') != 1:
    raise SystemExit('FATAL[B1diag]: sideload diagnostic hook count is not one')
if 'LCEngineEntry.recordGuestDiagnostic(' in s:
    raise SystemExit('FATAL[B1diag]: side-load failures must not use the guest log')
PYB1DIAG
grep -q 'TreeNB\[B1diag\]' "$LOGGED_ERROR" \
  || { echo "FATAL[B1diag]: 侧载错误日志钩子未写入" >&2; exit 2; }
grep -q 'LCEngineEntry.recordSideloadDiagnostic' "$LOGGED_ERROR" \
  || { echo "FATAL[B1diag]: 侧载独立日志钩子未写入" >&2; exit 2; }
ok "B1diag: 侧载管线最终错误已接入独立脱敏日志"

# B1o. 品牌全量统一 —— openSSS → 🌲TreeNB（2026-11-27 真机截图反馈）
# ---------------------------------------------------------------------------
# 残留根因（此前只做白名单精确替换，漏改一大片）：
#   ① .strings 是 UTF-8 文本 old-style plist（Xcode 打包时才转 binary plist），
#      B1g2 只替换 8 条精确长句，剩下 106 条 value 里的 openSSS 全部原样；
#   ② DonationViewController.swift:21 的页面标题用的还是
#      NSLocalizedString("Support openSSS") —— B1g 只改了 ProfileViewController
#      的「入口」title，没改「赞助页」自身 title（截图「支持 openSSS」来源）；
#   ③ 系统设置 → 开发者模式里的 "Pair with openSSS" 是 iOS 按 Bonjour TXT
#      "name" 生成的，来自 MinimuxerConstants.defaultHostName（注释明确写了
#      「renaming only affects new pairings」，改名不影响配对文件身份）。
# 原则：只改用户可见的「产品自称」；致谢/版权/链接/数据库名/资源名一律保留
#   （openSSS Team、github.com/SheldonJoO/openSSS、SideStore、AltStore、
#     AppConstants.Database.name、openSSS.conf 资源名均不动）。
# 特别注意：只改 .strings 的 **value**，key 保持不变 —— 改 key 会让
#   NSLocalizedString 找不到词条而直接把英文 key 显示出来（历史踩坑）。
python3 - "$SSS" <<'PYB1O'
import sys, re, glob, os
root = sys.argv[1]

PROTECT = {
    'openSSS.conf': '\x01',
    'openSSS Team': '\x02',
    'github.com/SheldonJoO/openSSS': '\x03',
    'SideStore': '\x04',
    'AltStore': '\x05',
}
KEY_OVERRIDE = {
    'Support openSSS': '支持与动力',      # 用户明确指定
    'About openSSS': '关于 🌲TreeNB',
    'Open openSSS': '打开 🌲TreeNB',
    'openSSS': '🌲TreeNB',                # 通知标题 / 二维码页小字
}
line_re = re.compile(r'^(\s*"((?:[^"\\]|\\.)*)"\s*=\s*")((?:[^"\\]|\\.)*)("\s*;.*)$', re.M)

def brand(key, val):
    v = val
    for k, t in PROTECT.items():
        v = v.replace(k, t)
    v = v.replace('openSSS', '🌲TreeNB')
    for k, t in PROTECT.items():
        v = v.replace(t, k)
    return KEY_OVERRIDE.get(key, v)

changed_files, changed_vals = 0, 0
for p in glob.glob(root + '/**/*.strings', recursive=True):
    try:
        s = open(p, encoding='utf-8').read()
    except (UnicodeDecodeError, FileNotFoundError):
        continue
    hits = [m for m in line_re.finditer(s) if 'openSSS' in m.group(3) or m.group(2) in KEY_OVERRIDE]
    if not hits:
        continue
    s2 = line_re.sub(lambda m: m.group(1) + brand(m.group(2), m.group(3)) + m.group(4), s)
    if s2 != s:
        open(p, 'w', encoding='utf-8').write(s2)
        changed_files += 1
        changed_vals += len(hits)
print('  B1o strings: %d files, %d values rebranded' % (changed_files, changed_vals))

# Swift 侧：页面标题 / 主题预览 / 启动屏兜底 / 配对广播名
reps = [
    (root + '/AltStore/Shell/DonationViewController.swift',
     'title = NSLocalizedString("Support openSSS", comment: "")',
     'title = "支持与动力"'),
    (root + '/SideStore/Views/Settings/Advanced/UserCustomizations/ThemePickerView.swift',
     'Text("openSSS")', 'Text("🌲TreeNB")'),
    (root + '/SideStore/Views/SplashView.swift',
     '?? "openSSS"', '?? "🌲TreeNB"'),
    (root + '/Dependencies/minimuxer/Common/MinimuxerConstants.swift',
     'public static let defaultHostName = "openSSS"',
     'public static let defaultHostName = "TreeNB"'),
    (root + '/SideStore/Core/Certificates/CodeSignValidator.swift',
     'machineName.starts(with: "openSSS")',
     '(machineName.starts(with: "openSSS") || machineName.starts(with: "TreeNB"))'),
]
for p, a, b in reps:
    try:
        s = open(p, encoding='utf-8').read()
    except FileNotFoundError:
        print('  WARN missing', p); continue
    if b in s:
        print('  B1o already:', os.path.basename(p)); continue
    if a not in s:
        print('  WARN anchor not found:', os.path.basename(p), repr(a)); continue
    open(p, 'w', encoding='utf-8').write(s.replace(a, b, 1))
    print('  B1o patched:', os.path.basename(p))
PYB1O
LSTR="$SSS/AltStore/zh-Hans.lproj/Localizable.strings"
grep -q '"Support openSSS" = "支持与动力"' "$LSTR" \
  || { echo "FATAL[B1o]: 支持入口文案未归一" >&2; exit 2; }
if grep -q '"支持 openSSS"' "$LSTR"; then
  echo "FATAL[B1o]: 仍残留 支持 openSSS" >&2; exit 2
fi
grep -q 'title = "支持与动力"' "$SSS/AltStore/Shell/DonationViewController.swift" \
  || { echo "FATAL[B1o]: 赞助页标题未归一" >&2; exit 2; }
grep -q 'defaultHostName = "TreeNB"' "$SSS/Dependencies/minimuxer/Common/MinimuxerConstants.swift" \
  || { echo "FATAL[B1o]: 配对广播名未归一" >&2; exit 2; }
ok "B1o: 品牌全量统一已校验（.strings value / 赞助页 / 配对广播名）"

# B1p. 冻结用户已验收通过的 UI / 启动链基线（2026-11-27 用户要求「固定下」）
# ---------------------------------------------------------------------------
# 真机确认：全屏（无上下黑边）+ 0828 同款玻璃 v3 均正常。此后任何改动只要
# 破坏其中任一项，patch 阶段立即 FATAL，不再流出坏包。
# 历史上把界面搞坏的四种写法，逐条禁止重新出现：
#   ① tnbForceFullScreen（SceneDelegate 遍历 window 强改 frame）
#   ② B1k fullscreen（LaunchViewController.viewDidAppear 强改 view/window.frame）
#   ③ if false && !hasCompletedOnboarding（跳过引导页 → 新装卡「正在启动」）
#   ④ 任何启动闪屏遮罩（额外 UIWindow 层）
GLASS="$ROOT/Sources/Container/GlassChrome.swift"
LOGVC_FREEZE="$SSS/AltStore/LaunchViewController.swift"
grep -q 'TNB_GLASS_APPEARANCE_V2 installed (v3 liquid glass)' "$GLASS" \
  || { echo "FATAL[B1p]: 玻璃 v3 基线被改动" >&2; exit 2; }
grep -q 'TreeNB\[B1j\]' "$BOOTMGR" \
  || { echo "FATAL[B1p]: B1j VPN 防闪退丢失" >&2; exit 2; }
if grep -q 'tnbForceFullScreen' "$SCENEDELEGATE"; then
  echo "FATAL[B1p]: SceneDelegate frame 强制代码重新出现（会破坏全屏）" >&2; exit 2
fi
if grep -q 'TNBFlickerGuard.cover()' "$SCENEDELEGATE"; then
  echo "FATAL[B1p]: 闪屏遮罩重新出现（会破坏全屏）" >&2; exit 2
fi
if grep -q 'B1k\] fullscreen' "$LOGVC_FREEZE"; then
  echo "FATAL[B1p]: viewDidAppear frame 兜底重新出现（会破坏全屏）" >&2; exit 2
fi
if grep -q 'if false && !UserDefaults.standard.hasCompletedOnboarding' "$LOGVC_FREEZE"; then
  echo "FATAL[B1p]: 跳过引导页重新出现（新装会卡「正在启动」）" >&2; exit 2
fi
ok "B1p: 全屏 + 玻璃 v3 + B1j + 0419 启动链已冻结校验"

# B1r. 顶栏二级菜单基线（2026-11-27 用户截图反馈：标题被挤成 Tree...）
# ---------------------------------------------------------------------------
# 顶栏只保留一个左侧布局切换图标；星标/魔法棒/钥匙/安装全部收进右侧
# ellipsis.circle 菜单。禁止改回 ToolbarItemGroup 多按钮直排。
TOOLBAR="$ROOT/Sources/Container/ContainerRootView.swift"
grep -q 'ellipsis.circle' "$TOOLBAR" \
  || { echo "FATAL[B1r]: 顶栏二级菜单基线丢失" >&2; exit 2; }
if grep -q 'ToolbarItemGroup(placement: .navigationBarLeading)' "$TOOLBAR"; then
  echo "FATAL[B1r]: 左侧多按钮直排重新出现（会挤掉标题）" >&2
  exit 2
fi
ok "B1r: 顶栏二级菜单已冻结校验（左侧单图标 + 右侧 ⋯）"

# B1q. VPN 路由下 live UDID 查询规避（修 LocalDevVPN 路由下点定位必闪）
# ---------------------------------------------------------------------------
# 真机 .ips（2026-11-27 15:02:43 / 15:07:19，build 202611271439）经 Xcode 26
# dSYM 精确符号化，两份日志栈完全一致：
#   _platform_strlen → core::ffi::CStr::from_ptr → plist_new_string →
#   lockdownd_get_value → IdeviceGateway.syncGetLockdownValue(key:) →
#   IdeviceGateway.fetchUDID() → withFFIDispatch（com.apple.root.default-qos）。
# 也就是说闪退并非 DeveloperModeStatus，而是 **fetchUDID("UniqueDeviceID")**
# 在 LocalDevVPN 的 10.7.0.1/32 路由下进入 lockdownd FFI，C 字符串收到野指针
# -16 → strlen → SIGSEGV。B1n 只保护 Swift 侧 String(cString:)，保护不到
# Rust/C 内部的 CStr::from_ptr，所以 1439 包仍闪。
# 修法（两处，均不动定位会话本身）：
#   ① MinimuxerImpl.isReady() 里的 fetchUDID() 只用于 verbose 日志；VPN 已连
#      时直接跳过这次设备往返，用占位字符串写日志。
#   ② MinimuxerWrapper.fetchUDID(forceLive:) 在 VPN 已连时优先返回 Keychain
#      缓存；无缓存则抛出可恢复错误而不是进 FFI。
# 配对/定位/签名的真实设备操作仍走原路径，只是不再做这次致命的 UDID 在线校验。
MINIMUX_IMPL="$SSS/Dependencies/minimuxer/Sources/MinimuxerImpl.swift"
MINIMUX_WRAP="$SSS/SideStore/Core/DeviceApi/MinimuxerWrapper.swift"
for F in "$MINIMUX_IMPL" "$MINIMUX_WRAP"; do
  [ -f "$F" ] || { echo "FATAL[B1q]: 缺少 $F" >&2; exit 2; }
done
python3 - "$MINIMUX_IMPL" "$MINIMUX_WRAP" <<'PYB1Q'
import sys
impl_path, wrap_path = sys.argv[1:]

# ① isReady() 里的 UDID 只进 verboseLog，VPN 下跳过设备往返。
s = open(impl_path, encoding='utf-8').read()
old_ready = '''        let deviceUDID: String
        do {
            deviceUDID = try await fetchUDID()
        } catch {
            return .failure(error)
        }
'''
new_ready = '''        let deviceUDID: String
        // TreeNB[B1q]: VPN(utun/10.7.0.1) 下 fetchUDID 会进入 lockdownd FFI，
        // CStr::from_ptr 收到野指针 -16 → strlen → SIGSEGV（真机两次 .ips 已
        // dSYM 符号化确认）。这里的值只用于下面的 verboseLog，VPN 下用占位符。
        if self.network.isUTunAvailable {
            deviceUDID = "localVPN (live UDID check skipped by TreeNB[B1q])"
        } else {
            do {
                deviceUDID = try await fetchUDID()
            } catch {
                return .failure(error)
            }
        }
'''
if 'TreeNB[B1q]' in s:
    print('  B1q already present: MinimuxerImpl.swift')
else:
    if old_ready not in s:
        raise SystemExit('FATAL[B1q]: 未找到 isReady 的 fetchUDID 锚点')
    s = s.replace(old_ready, new_ready, 1)
    open(impl_path, 'w', encoding='utf-8').write(s)
    print('  B1q patched: MinimuxerImpl.swift')

# ② 强制在线 UDID 查询：VPN 下改走 Keychain 缓存，无缓存则抛出可恢复错误。
s = open(wrap_path, encoding='utf-8').read()
old_cache = '''    if !forceLive, let cachedUDID = Keychain.shared.deviceUDID, !cachedUDID.isEmpty {
        debugLog("[openSSS] fetchUDID() returning cached UDID from Keychain: \\(cachedUDID)")
        return cachedUDID
    }
'''
new_cache = '''    // TreeNB[B1q]: LocalDevVPN 已连时，live UDID 查询会进 lockdownd FFI 并
    // 因 C 字符串野指针 -16 直接 SIGSEGV。VPN 下即使 forceLive 也只认缓存；
    // 没有缓存就抛可恢复错误，绝不让进程走进 FFI。
    let vpnRouteActive = Minimuxer.shared.network.isUTunAvailable
    if (vpnRouteActive || !forceLive), let cachedUDID = Keychain.shared.deviceUDID, !cachedUDID.isEmpty {
        debugLog("[openSSS] fetchUDID() returning cached UDID from Keychain: \\(cachedUDID)")
        return cachedUDID
    }
    if vpnRouteActive {
        throw OperationError.unknownUDID(reason: "LocalDevVPN route active; live UDID check skipped by TreeNB[B1q]")
    }
'''
if 'TreeNB[B1q]' in s:
    print('  B1q already present: MinimuxerWrapper.swift')
else:
    if old_cache not in s:
        raise SystemExit('FATAL[B1q]: 未找到 fetchUDID 缓存锚点')
    s = s.replace(old_cache, new_cache, 1)
    open(wrap_path, 'w', encoding='utf-8').write(s)
    print('  B1q patched: MinimuxerWrapper.swift')
PYB1Q
python3 - "$MINIMUX_IMPL" "$MINIMUX_WRAP" <<'PYVPN'
import sys
helper = r'''

// TreeNB[B1vpn]: require LocalDevVPN's numeric utun address, not any tunnel interface.
@inline(__always)
private func tnbIsLocalDevVPNActive() -> Bool {
    var interfaces: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&interfaces) == 0, let first = interfaces else { return false }
    defer { freeifaddrs(interfaces) }
    var cursor: UnsafeMutablePointer<ifaddrs>? = first
    while let current = cursor {
        defer { cursor = current.pointee.ifa_next }
        guard let address = current.pointee.ifa_addr,
              address.pointee.sa_family == UInt8(AF_INET),
              current.pointee.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
        let name = String(cString: current.pointee.ifa_name)
        guard name.hasPrefix("utun") else { continue }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host,
                          socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
        if String(cString: host) == "10.7.0.1" { return true }
    }
    return false
}
'''
for path in sys.argv[1:]:
    s = open(path, encoding='utf-8').read()
    s = s.replace('Minimuxer.shared.network.isUTunAvailable', 'tnbIsLocalDevVPNActive()')
    s = s.replace('self.network.isUTunAvailable', 'tnbIsLocalDevVPNActive()')
    if 'private func tnbIsLocalDevVPNActive()' not in s:
        s = s.rstrip() + '\n' + helper
    if '.network.isUTunAvailable' in s or 'func tnbIsLocalDevVPNActive()' not in s:
        raise SystemExit(f'FATAL[B1vpn]: incomplete strict VPN guard in {path}')
    open(path, 'w', encoding='utf-8').write(s)
PYVPN
for F in "$MINIMUX_IMPL" "$MINIMUX_WRAP"; do
  grep -q 'tnbIsLocalDevVPNActive' "$F" \
    || { echo "FATAL[B1vpn]: $F 未写入严格 VPN 防护" >&2; exit 2; }
done
ok "B1q: live UDID 查询在 VPN 路由下已改为缓存/占位，杜绝 lockdownd FFI 野指针"

# B1s. 定位页 DeveloperModeStatus 查询 VPN 下跳过（修 1620 包点定位必闪）
# ---------------------------------------------------------------------------
# 真机 .ips（2026-11-27 18:34:34，build 202611271620，UUID 88219666-2392-3715-
# 97b0-60b9c3268757）用 UUID 完全匹配的 dSYM 精确符号化：
#   _platform_strlen → core::ffi::CStr::from_ptr → plist_new_string →
#   lockdownd_get_value → IdeviceGateway.syncIsDeveloperModeEnabled() →
#   IdeviceGateway.isDeveloperModeEnabled() → withFFIDispatch。
# 上次 B1q 用的是 UUID 不匹配的诊断 dSYM（5AA54F4D vs 崩溃日志 a4e2b4ff），
# 误判成 fetchUDID，只堵了 UDID 那条 lockdownd 查询，这条 DeveloperModeStatus
# 没堵，于是 1620 包点定位仍闪。
# 0419 完美基线是纯 Container 壳，定位页不进入 IdeviceGateway 的 lockdownd
# FFI，所以不闪。
# 修法（不动定位会话本身）：VPN(utun/10.7.0.1) 已连时，isDeveloperModeEnabled()
# 直接返回安全值 true（假定已开启），setLocation catch 里的二次查询同样跳过。
# 只影响这个纯展示用的开发者模式状态；虚拟定位(DVT)、配对、签名全走原路径。
LOCSVC="$SSS/AltStore/Shell/LocationSimulationService.swift"
if [ -f "$LOCSVC" ]; then
  python3 - "$LOCSVC" <<'PYB1S'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()

old_dev = '''    /// Reads Developer Mode from the device (lockdown DeveloperModeStatus).
    func isDeveloperModeEnabled() async throws -> Bool
    {
        do
        {
            return try await gateway.isDeveloperModeEnabled()
        }
        catch
        {
            throw Self.mapError(error)
        }
    }
'''
new_dev = '''    /// Reads Developer Mode from the device (lockdown DeveloperModeStatus).
    func isDeveloperModeEnabled() async throws -> Bool
    {
        // TreeNB[B1s]: VPN(utun / 10.7.0.1/32) 下 DeveloperModeStatus 的
        // lockdownd_get_value 会进 Rust CStr::from_ptr 野指针 -16 → SIGSEGV
        // （真机 .ips 2026-11-27 18:34，UUID 匹配的 dSYM 已确认）。
        // VPN 下假定开发者模式已开启，不进设备 FFI；定位会话本身不动。
        if tnbLocationVPNRouteActive() {
            debugLog("[TreeNB][B1s] VPN active, skip DeveloperModeStatus lockdownd query")
            return true
        }
        do
        {
            return try await gateway.isDeveloperModeEnabled()
        }
        catch
        {
            throw Self.mapError(error)
        }
    }
'''

old_catch = '''            if let developerMode = try? await gateway.isDeveloperModeEnabled(), !developerMode
'''
new_catch = '''            // TreeNB[B1s]: VPN 下跳过 DeveloperModeStatus 查询，避免 FFI 野指针闪退。
            if !tnbLocationVPNRouteActive(),
               let developerMode = try? await gateway.isDeveloperModeEnabled(), !developerMode
'''

helper = r'''
// TreeNB[B1s] VPN 路由检测：仅接受 LocalDevVPN 的数字地址，不把任意 utun 当成 VPN。
@inline(__always)
private func tnbLocationVPNRouteActive() -> Bool {
    var interfaces: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&interfaces) == 0, let first = interfaces else { return false }
    defer { freeifaddrs(interfaces) }
    var cursor: UnsafeMutablePointer<ifaddrs>? = first
    while let current = cursor {
        defer { cursor = current.pointee.ifa_next }
        guard let address = current.pointee.ifa_addr,
              address.pointee.sa_family == UInt8(AF_INET),
              current.pointee.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
        guard String(cString: current.pointee.ifa_name).hasPrefix("utun") else { continue }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host,
                          socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
        if String(cString: host) == "10.7.0.1" { return true }
    }
    return false
}
// ===== /TreeNB[B1s] =====
'''

if 'TreeNB[B1s]' in s:
    print('  B1s already present:', p.split('/')[-1])
else:
    if old_dev not in s:
        raise SystemExit('FATAL[B1s]: 未找到 isDeveloperModeEnabled 锚点')
    if old_catch not in s:
        raise SystemExit('FATAL[B1s]: 未找到 setLocation catch 锚点')
    s = s.replace(old_dev, new_dev, 1)
    s = s.replace(old_catch, new_catch, 1)
    idx = s.rfind('\n#endif')
    if idx < 0:
        raise SystemExit('FATAL[B1s]: 未找到文件末尾 #endif')
    s = s[:idx] + '\n' + helper + s[idx:]
    open(p, 'w', encoding='utf-8').write(s)
    print('  B1s patched: LocationSimulationService.swift')
PYB1S
  grep -q 'TreeNB\[B1s\]' "$LOCSVC" \
    || { echo "FATAL[B1s]: 定位 DeveloperModeStatus VPN 防护未写入" >&2; exit 2; }
  ok "B1s: 定位页 DeveloperModeStatus 查询在 VPN 下已跳过"
else
  echo "FATAL[B1s]: 缺少 $LOCSVC，无法修复定位闪退" >&2
  exit 2
fi

# B1x. 配对帮助与可选 Lockdown 状态（2026-11-29 截图反馈）
# ---------------------------------------------------------------------------
# Remote Pairing 已激活时，Lockdown 只是备用配对方式，不能显示成红色阻断错误。
# 帮助入口固定使用 TreeNB 自己的文档，不再把用户引向 SideStore 网站。
PAIR_MGMT="$SSS/SideStore/Views/Settings/Advanced/PairingFile/PairingFileManagementView.swift"
[ -f "$PAIR_MGMT" ] || { echo "FATAL[B1x]: 缺少 $PAIR_MGMT" >&2; exit 2; }
python3 - "$PAIR_MGMT" <<'PYB1X'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'TreeNB[B1x]' in s:
    print('  B1x already present:', p.split('/')[-1])
else:
    old_call = '                        missingCardHeader(for: proto)'
    new_call = '                        missingCardHeader(for: proto, isOptional: proto == .lockdown && viewModel.activeProtocol == .rppairing)'
    old_header = '''    private func missingCardHeader(for proto: PairingProtocol) -> some View {
        HStack(spacing: 12) {
            Image(systemName: proto == .rppairing ? "bolt.horizontal.circle" : "lock.shield")
                .font(.system(size: 22))
                .foregroundColor(Color.shellSecondaryText)

            Text(proto == .rppairing ? NSLocalizedString("Remote Pairing File", comment: "") : NSLocalizedString("Lockdown Pairing File", comment: ""))
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(Color.shellPrimaryText)

            Spacer()

            Text("Missing")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.red)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.red.opacity(0.15))
                .cornerRadius(6)
'''
    new_header = '''    // TreeNB[B1x]: Remote Pairing 可用时，Lockdown 缺失只是可选备用方式未配置。
    private func missingCardHeader(for proto: PairingProtocol, isOptional: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: proto == .rppairing ? "bolt.horizontal.circle" : "lock.shield")
                .font(.system(size: 22))
                .foregroundColor(Color.shellSecondaryText)

            Text(proto == .rppairing ? NSLocalizedString("Remote Pairing File", comment: "") : NSLocalizedString("Lockdown Pairing File", comment: ""))
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(Color.shellPrimaryText)

            Spacer()

            Text(isOptional ? "可选 · 未配置" : "未配置")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(isOptional ? Color.shellSecondaryText : .orange)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background((isOptional ? Color.shellSecondaryText : Color.orange).opacity(0.15))
                .cornerRadius(6)
'''
    management_anchor = '''            VStack(spacing: 0) {
                SwiftUI.Button(action: {
                    viewModel.confirmReset()
'''
    management_link = '''            VStack(spacing: 0) {
                Link(destination: URL(string: "https://treenb.idoer.help/help/pairing-file/")!) {
                    HStack(spacing: 12) {
                        Image(systemName: "questionmark.circle")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(Color.shellPrimaryText)
                        Text("TreeNB 配对与使用帮助")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(Color.shellPrimaryText)
                        Spacer()
                        Image(systemName: "safari")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(Color.shellSecondaryText)
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 50)
                }

                SwiftUI.Button(action: {
                    viewModel.confirmReset()
'''
    for anchor in (old_call, old_header, management_anchor):
        if anchor not in s:
            raise SystemExit('FATAL[B1x]: 配对界面补丁锚点缺失')
    s = s.replace(old_call, new_call, 1)
    s = s.replace(old_header, new_header, 1)
    s = s.replace(management_anchor, management_link, 1)
    open(p, 'w', encoding='utf-8').write(s)
    print('  B1x patched: PairingFileManagementView.swift')
PYB1X
grep -q '可选 · 未配置' "$PAIR_MGMT" \
  || { echo "FATAL[B1x]: 可选 Lockdown 状态未写入" >&2; exit 2; }
grep -q 'https://treenb.idoer.help/help/pairing-file/' "$PAIR_MGMT" \
  || { echo "FATAL[B1x]: TreeNB 配对帮助链接未写入" >&2; exit 2; }
ok "B1x: Remote Pairing 下 Lockdown 缺失不再报红，配对帮助指向 TreeNB 文档"

# B1u. 重签/证书 UX 优化（修“反人性”流程）
# ---------------------------------------------------------------------------
# 真机截图 IMG_3555~3563（2026-11-27 20:08-20:16）反馈：
#   1) 证书页左滑“激活”对只有公钥的远程证书 (R) 也可点，点了才报
#      “Cannot activate certificate: private key missing.” —— 明知失败还给按钮。
#      修：只有 hasPrivateKey(for:) 为 true 才显示 Activate。
#   2) 重签页英文错误（Team ID / 其他签名工具）甩给用户看不懂。
#      修：错误文案中文化，并给出明确下一步指引。
#   ★ 不动 bundle id 计算/签名流水线/全屏/玻璃/B1s。
CERTS_LIST="$SSS/SideStore/Views/Settings/Advanced/Certificates/CertificatesListView.swift"
if [ -f "$CERTS_LIST" ]; then
  python3 - "$CERTS_LIST" <<'PYB1U'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'TreeNB[B1u]' in s:
    print('  B1u already present:', p.split('/')[-1])
else:
    old = '''                            } else {
                                SwiftUI.Button {
                                    viewModel.makeCertificateActive(cert)
                                } label: {
                                    Label("Activate", systemImage: "checkmark.seal")
                                }
                                .tint(.green)
                            }
'''
    new = '''                            } else if viewModel.hasPrivateKey(for: cert) {
                                // TreeNB[B1u]: 只有带私钥的证书才显示 Activate，
                                // 避免点了才报 private key missing 的反人性体验。
                                SwiftUI.Button {
                                    viewModel.makeCertificateActive(cert)
                                } label: {
                                    Label("Activate", systemImage: "checkmark.seal")
                                }
                                .tint(.green)
                            }
'''
    if old not in s:
        raise SystemExit('FATAL[B1u]: 未找到证书激活按钮锚点')
    s = s.replace(old, new, 1)
    open(p, 'w', encoding='utf-8').write(s)
    print('  B1u patched: CertificatesListView.swift (私钥防护)')
PYB1U
  grep -q 'TreeNB\[B1u\]' "$CERTS_LIST" \
    || { echo "FATAL[B1u]: 证书激活防护未写入" >&2; exit 2; }
  ok "B1u: 证书页无私钥证书不再显示激活按钮"
else
  echo "FATAL[B1u]: 缺少 $CERTS_LIST" >&2
  exit 2
fi

# B1v. 重签失败错误中文化（修 Apple 英文错误甩给用户）
# ---------------------------------------------------------------------------
# 截图 IMG_3563：重签失败弹 “Unable to find a team with the given Team ID
# '68LPZ6ZK87' to which you belong...(-1)”。这是 Apple 服务器返回，根因是
# 当前登录的 Apple ID 不属于旧团队（换 id 侧载进来的签名团队）。
# 修：把这类动态英文错误映射成中文 + 明确下一步，不甩原始英文。
RESIGN_VC="$SSS/AltStore/Authentication/ResignAltStoreViewController.swift"
if [ -f "$RESIGN_VC" ]; then
  python3 - "$RESIGN_VC" <<'PYB1V'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'TreeNB[B1v]' in s:
    print('  B1v already present:', p.split('/')[-1])
else:
    old_msg = 'message: error.localizedFailureReason ?? error.localizedDescription, preferredStyle: .alert)'
    new_msg = 'message: tnbLocalizedResignError(error.localizedFailureReason ?? error.localizedDescription), preferredStyle: .alert)'
    if old_msg not in s:
        raise SystemExit('FATAL[B1v]: 未找到重签失败 alert 锚点')
    s = s.replace(old_msg, new_msg, 1)
    helper = r'''
// TreeNB[B1v]: 把重签失败时 Apple 返回的英文错误转成人能看懂的中文指引。
// 只改展示文案，不改错误本身、不改签名流程。
@inline(__always)
private func tnbLocalizedResignError(_ raw: String) -> String {
    let lower = raw.lowercased()
    if lower.contains("unable to find a team") || lower.contains("team id") {
        var teamID = ""
        if let range = raw.range(of: "Team ID '") {
            let rest = raw[range.upperBound...]
            if let end = rest.firstIndex(of: "'") { teamID = String(rest[..<end]) }
        }
        let suffix = teamID.isEmpty ? "" : "（团队 \(teamID)）"
        return "当前登录的 Apple ID 不属于这个开发团队\(suffix)，无法用它重签。"
            + "\n\n解决办法：\n"
            + "1) 到「我的 → 账号」登录当初电脑签名用的那个 Apple ID，再重签（保持原应用，不换 id）；\n"
            + "2) 或改用「换 id 重签」，用当前账号签一个新标识的应用，重装一次后即可正常使用。"
    }
    if lower.contains("private key") || lower.contains("no identities") {
        return "签名证书缺少私钥，无法重签。请在「我的 → 证书」选择带私钥（公钥+私钥）的证书，或重新导入 .p12。"
    }
    if lower.contains("expired") {
        return "签名证书已过期。请用当前 Apple ID 重新申请证书后再重签。"
    }
    return raw
}
// ===== /TreeNB[B1v] =====
'''
    idx = s.rfind('\n}')
    if idx < 0:
        raise SystemExit('FATAL[B1v]: 未找到文件结尾')
    # 插在最后一个 }（private extension 结束括号）之后，作为顶层函数，
    # 避免变成 extension 实例方法带来的调用歧义。
    s = s[:idx + 2] + '\n' + helper + s[idx + 2:]
    open(p, 'w', encoding='utf-8').write(s)
    print('  B1v patched: ResignAltStoreViewController.swift (错误中文化)')
PYB1V
  grep -q 'TreeNB\[B1v\]' "$RESIGN_VC" \
    || { echo "FATAL[B1v]: 重签错误中文化未写入" >&2; exit 2; }
  ok "B1v: 重签失败英文错误已中文化并给出操作指引"
else
  echo "FATAL[B1v]: 缺少 $RESIGN_VC" >&2
  exit 2
fi

# B1w3. CertificateManager 原样保存导入的 p12，并对 Keychain 写入做回读验证。
# 上游 setActiveCertificate 会重新导出 p12，且属性包装器吞掉写入错误；切换到
# 已保存账号时可能出现 JSON 已切换、活跃证书却为空或不是原证书。
CERT_MANAGER_FILE="$SSS/SideStore/Core/Certificates/CertificateManager.swift"
python3 - "$CERT_MANAGER_FILE" <<'PYB1W3'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
marker = 'TreeNB[B1w3]'
if marker in s:
    print('  B1w3 CertificateManager 已注入（幂等）')
else:
    old = '''    /// Sets active signing certificate in memory cache, encrypts and persists to Keychain.
    public func setActiveCertificate(_ cert: ALTCertificate?) throws {'''
    new = '''    // TreeNB[B1w3]: 原样激活已导入 p12，不重新签发、不重新导出。
    public func activateStoredCertificate(p12Data: Data, password: String?) throws {
        let cert = try Self.parse(p12Data, password: password)
        let previousData = Keychain.shared.signingCertificate
        let previousPassword = Keychain.shared.signingCertificatePassword
        do {
            try Keychain.shared.setSigningCertificate(p12Data, password: password)
            saveCertificate(cert)
            self.activeCertificate = ActiveSigningCertificate(certificate: cert, p12Data: p12Data, password: password)
        } catch {
            try? Keychain.shared.setSigningCertificate(previousData, password: previousPassword)
            _ = try? loadActiveCertificate()
            throw error
        }
    }

    /// Sets active signing certificate in memory cache, encrypts and persists to Keychain.
    public func setActiveCertificate(_ cert: ALTCertificate?) throws {'''
    if old not in s:
        raise SystemExit('FATAL[B1w3]: CertificateManager 激活方法锚点缺失')
    s = s.replace(old, new, 1)
    open(p, 'w', encoding='utf-8').write(s)
    print('  B1w3 CertificateManager 原样证书激活已注入')
PYB1W3

# B1w. 多 Apple ID 保险库：凭据/团队/证书独立持久化，切换即激活（不重登）
# ---------------------------------------------------------------------------
# 用户侧需求：TreeNB 固定保存多 Apple ID；电脑侧载用过的 id 证书带过来继续用；
# 手机可换另一个 id；切换时团队可选；两条路并存互不吊销。
# 上游缺陷：Keychain 只存一份凭据，AuthManager.switchActiveTeam() 只翻数据库标记，
# 所以切到别的 id 时凭据不匹配 → 被迫重新登录（用户截图里的痛点）。
# 修法：Keychain 增加 vault 存储；ImportExport 增加纯解密/加密接口；
# AppleIDsViewController 的“切换到此 Apple ID”优先走 vault 激活。
KEYCHAIN_FILE="$SSS/AltStore/Core/Components/Keychain.swift"
IMPEXPORT_FILE="$SSS/SideStore/Utils/importexport/ImportExport.swift"
APPLE_IDS_FILE="$SSS/AltStore/Shell/AppleIDsViewController.swift"

python3 - "$KEYCHAIN_FILE" "$IMPEXPORT_FILE" "$APPLE_IDS_FILE" <<'PYB1W'
import sys
kc_path, ie_path, ai_path = sys.argv[1:]

# 1) Keychain: 保险库数据项必须区分“不存在”和“读取/写入失败”
s = open(kc_path, encoding='utf-8').read()
if 'TreeNB[B1w]' not in s:
    anchor = '    @KeychainItem(key: "deviceUDID")\n    public var deviceUDID: String?\n'
    if anchor not in s:
        raise SystemExit('FATAL[B1w]: Keychain deviceUDID 锚点缺失')
    injection = r'''
    // TreeNB[B1w]: 多 Apple ID 保险库（每个 id 的账号/证书/团队/anisette 独立保存）
    public func readAccountVaultData() throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Bundle.Info.appbundleIdentifier,
            kSecAttrAccount as String: "tnbAccountVaultV1",
            kSecAttrSynchronizable as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        guard let data = result as? Data else {
            throw NSError(domain: "TreeNB.Keychain", code: Int(errSecDecode))
        }
        return data
    }

    // TreeNB[B1w3]: 活跃账号状态必须可验证地写入，不能依赖丢弃错误的属性包装器。
    public func setAccountCredentials(email: String?, password: String?, adsid: String?,
                                      token: String?, anisetteIdentifier: String?, anisetteBlob: String?) throws {
        let previous = (appleIDEmailAddress, appleIDPassword, appleIDAdsid,
                        appleIDXcodeToken, identifier, adiPb)
        do {
            try setString(email, key: "appleIDEmailAddress")
            try setString(password, key: "appleIDPassword")
            try setString(adsid, key: "appleIDAdsid")
            try setString(token, key: "appleIDXcodeToken")
            try setString(anisetteIdentifier, key: "identifier")
            try setString(anisetteBlob, key: "adiPb")
            guard appleIDEmailAddress == email, appleIDPassword == password,
                  appleIDAdsid == adsid, appleIDXcodeToken == token,
                  identifier == anisetteIdentifier, adiPb == anisetteBlob else {
                throw NSError(domain: "TreeNB.Keychain", code: Int(errSecVerifyFailed))
            }
        } catch {
            try? setString(previous.0, key: "appleIDEmailAddress")
            try? setString(previous.1, key: "appleIDPassword")
            try? setString(previous.2, key: "appleIDAdsid")
            try? setString(previous.3, key: "appleIDXcodeToken")
            try? setString(previous.4, key: "identifier")
            try? setString(previous.5, key: "adiPb")
            throw error
        }
    }

    private func setString(_ value: String?, key: String) throws {
        if let value {
            try keychain.set(value, key: key)
        } else {
            try keychain.remove(key)
        }
    }

    // TreeNB[B1w3]: 原样保存账号切换所需的 p12 与密码。
    public func setSigningCertificate(_ data: Data?, password: String?) throws {
        let previousData = signingCertificate
        let previousPassword = signingCertificatePassword
        do {
            if let data {
                try keychain.set(data, key: "signingCertificate")
            } else {
                try keychain.remove("signingCertificate")
            }
            try setString(password, key: "signingCertificatePassword")
            guard signingCertificate == data, signingCertificatePassword == password else {
                throw NSError(domain: "TreeNB.Keychain", code: Int(errSecVerifyFailed))
            }
        } catch {
            if let previousData {
                try? keychain.set(previousData, key: "signingCertificate")
            } else {
                try? keychain.remove("signingCertificate")
            }
            try? setString(previousPassword, key: "signingCertificatePassword")
            throw error
        }
    }

    public func writeAccountVaultData(_ data: Data) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Bundle.Info.appbundleIdentifier,
            kSecAttrAccount as String: "tnbAccountVaultV1",
            kSecAttrSynchronizable as String: true,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery.merge(attributes) { _, new in new }
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(addStatus))
            }
        } else if status != errSecSuccess {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
'''
    if 'import Security' not in s:
        s = s.replace('import Foundation', 'import Foundation\nimport Security', 1)
    s = s.replace(anchor, anchor + injection, 1)
    open(kc_path, 'w', encoding='utf-8').write(s)
    print('  B1w patched: Keychain.swift (throwing account vault item)')

# 2) ImportExport: 纯解密/纯加密，供保险库导入导出而不覆盖当前账号
s = open(ie_path, encoding='utf-8').read()
if 'TreeNB[B1w]' not in s:
    anchor = '    public static func importAccount(_ encryptedData: Data, filePassword: String) async throws -> ImportedAccount {\n'
    if anchor not in s:
        raise SystemExit('FATAL[B1w]: ImportExport.importAccount 锚点缺失')
    helpers = r'''    // TreeNB[B1w]: 只解密账号配置，不 signOut / 不覆盖当前激活账号。
    // 保险库用它把电脑侧的 id 收编为一条记录，由用户决定何时切换。
    public static func decryptAccount(_ encryptedData: Data, filePassword: String) throws -> ImportedAccount {
        guard encryptedData.count > 16 else { throw BackupEncryptionError.invalidDataFormat }
        let salt = encryptedData.prefix(16)
        let ciphertext = encryptedData.dropFirst(16)
        let key = deriveKey(password: filePassword, salt: salt)
        do {
            let sealedBox = try AES.GCM.SealedBox(combined: ciphertext)
            let decrypted = try AES.GCM.open(sealedBox, using: key)
            return try Foundation.JSONDecoder().decode(ImportedAccount.self, from: decrypted)
        } catch {
            throw BackupEncryptionError.decryptionFailed
        }
    }

    // TreeNB[B1w]: 把保险库记录导出为电脑可用的加密账号配置。
    public static func encryptAccount(_ account: ImportedAccount, filePassword: String) throws -> Data {
        let jsonData = try Foundation.JSONEncoder().encode(account)
        var salt = Data(count: 16)
        let result = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        guard result == errSecSuccess else { throw OperationError.invalidParameters("Failed to generate random salt.") }
        let key = deriveKey(password: filePassword, salt: salt)
        let sealedBox = try AES.GCM.seal(jsonData, using: key)
        guard let combined = sealedBox.combined else { throw OperationError.invalidParameters("Encryption payload failed.") }
        var finalData = Data()
        finalData.append(salt)
        finalData.append(combined)
        return finalData
    }

'''
    s = s.replace(anchor, helpers + anchor, 1)
    open(ie_path, 'w', encoding='utf-8').write(s)
    print('  B1w patched: ImportExport.swift (decrypt/encrypt helpers)')

# 3) AppleIDsViewController: 有保存凭据时直接激活，不再要求重新登录
s = open(ai_path, encoding='utf-8').read()
if 'TreeNB[B1w]' not in s:
    old = '''        else
        {
            let alert = UIAlertController(
                title: row.appleID,
                message: NSLocalizedString(
                    "Sign in again with this Apple ID to switch to it. Your other Apple IDs stay saved on this device.", comment: ""),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(
                title: NSLocalizedString("Sign In & Switch", comment: ""), style: .default
            ) { [weak self] _ in
                self?.signIn(offerResignAfterSwitch: true)
            })
            alert.addAction(UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel))
            present(alert, animated: true)
        }
'''
    if old not in s:
        raise SystemExit('FATAL[B1w]: AppleIDsViewController switchTo else 锚点缺失')
    new = '''        else
        {
            // TreeNB[B1w]: 保险库里有这个 id 的凭据 → 整包回写 Keychain 直接激活，
            // 不再要求重新输入账号密码；团队由上面的团队列表决定。
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard let record = TNBAccountVault.shared.record(forEmail: row.appleID),
                      record.hasUsableCredentials else
                {
                    let alert = UIAlertController(
                        title: row.appleID,
                        message: "这个 Apple ID 的登录凭据没有保存在本机。登录后会自动存进保险库，以后切换就不用再登录了。",
                        preferredStyle: .alert
                    )
                    alert.addAction(UIAlertAction(
                        title: NSLocalizedString("Sign In & Switch", comment: ""), style: .default
                    ) { [weak self] _ in
                        self?.signIn(offerResignAfterSwitch: true)
                    })
                    alert.addAction(UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel))
                    self.present(alert, animated: true)
                    return
                }
                do
                {
                    try await TNBAccountVault.shared.activate(accountID: record.id,
                                                              teamIdentifier: row.teamIdentifier)
                    self.reload()
                    ToastView(
                        text: String(format: NSLocalizedString("Switched to %@", comment: ""), row.appleID),
                        detailText: "已使用保存的登录态和证书，无需重新登录。"
                    ).show(in: self.view)
                }
                catch
                {
                    ToastView(error: error).show(in: self.view)
                }
            }
        }
'''
    s = s.replace(old, new, 1)
    open(ai_path, 'w', encoding='utf-8').write(s)
    print('  B1w patched: AppleIDsViewController.swift (vault activation)')

# 4) 普通登录成功也必须收编；否则从原 Apple ID 页登录的新 id 不会进保险库。
s = open(ai_path, encoding='utf-8').read()
if 'TreeNB[B1w2]' not in s:
    old = '''                debugLog("[AppleIDsVC] Signed in for team: \\(result.team.name) (\\(result.team.identifier))")
                didSignIn = true
'''
    new = '''                debugLog("[AppleIDsVC] Signed in for team: \\(result.team.name) (\\(result.team.identifier))")
                // TreeNB[B1w2]: 登录成功后立即归档，切换时不再要求重新登录。
                try TNBAccountVault.shared.captureCurrentAsNewAccount(source: "local")
                didSignIn = true
'''
    if old not in s:
        raise SystemExit('FATAL[B1w2]: 普通登录 capture 锚点缺失')
    s = s.replace(old, new, 1)
    open(ai_path, 'w', encoding='utf-8').write(s)
    print('  B1w2 patched: AppleIDsViewController.swift (capture after sign-in)')
PYB1W

for f in "$KEYCHAIN_FILE" "$IMPEXPORT_FILE" "$APPLE_IDS_FILE"; do
  grep -q 'TreeNB\[B1w\]' "$f" || { echo "FATAL[B1w]: 保险库补丁未写入 $f" >&2; exit 2; }
done
ok "B1w: 多 Apple ID 保险库（切换即激活 / 团队可选 / 电脑证书导入）"

# B1u2. 多证书可见切换 + 原始 p12 原样激活。
# ---------------------------------------------------------------------------
# 291158 真机截图：两张本地证书都有私钥，但切换只藏在左滑/长按里；
# 上游激活还会重新导出 p12，把用户导入时的密码和字节改变了。
KEYCHAIN_FILE="$SSS/AltStore/Core/Components/Keychain.swift"
CERT_MANAGER_FILE="$SSS/SideStore/Core/Certificates/CertificateManager.swift"
CERT_VIEW_MODEL="$SSS/SideStore/Views/Settings/Advanced/Certificates/CertificatesViewModel.swift"
CERT_ROW="$SSS/SideStore/Views/Settings/Advanced/Certificates/CertificateRowView.swift"
CERT_ACTIVE="$SSS/SideStore/Views/Settings/Advanced/Certificates/ActiveCertSectionView.swift"
CERT_LIST="$SSS/SideStore/Views/Settings/Advanced/Certificates/CertificatesListView.swift"
IMPEXPORT_FILE="$SSS/SideStore/Utils/importexport/ImportExport.swift"
APPLE_IDS_FILE="$SSS/AltStore/Shell/AppleIDsViewController.swift"

python3 - "$KEYCHAIN_FILE" "$CERT_MANAGER_FILE" "$CERT_VIEW_MODEL" "$CERT_ROW" \
  "$CERT_ACTIVE" "$CERT_LIST" "$IMPEXPORT_FILE" "$APPLE_IDS_FILE" <<'PYB1U2'
import sys

keychain_path, manager_path, vm_path, row_path, active_path, list_path, import_path, appleids_path = sys.argv[1:]

def read(path):
    return open(path, encoding='utf-8').read()

def write(path, source):
    open(path, 'w', encoding='utf-8').write(source)

def replace(source, old, new, label, count=1):
    actual = source.count(old)
    if actual != count:
        raise SystemExit(f'FATAL[B1u2]: {label} 锚点数量异常: {actual}')
    return source.replace(old, new, count)

s = read(keychain_path)
if 'TreeNB[B1u2]' not in s:
    anchor = '    private init()\n'
    methods = '''    // TreeNB[B1u2]: 每张本地证书独立保存原始 p12 和密码，切换时不重新导出。
    public func setImportedCertificate(_ data: Data, password: String?, for serial: String) throws {
        let dataKey = "importedCert_" + serial
        let passwordKey = "importedCertPassword_" + serial
        let previousData = try? keychain.getData(dataKey)
        let previousPassword = try? keychain.getString(passwordKey)
        do {
            try keychain.set(data, key: dataKey)
            try setString(password ?? "", key: passwordKey)
            guard try keychain.getData(dataKey) == data,
                  importedCertificatePassword(for: serial) == (password ?? "") else {
                throw NSError(domain: "TreeNB.Keychain", code: Int(errSecVerifyFailed))
            }
        } catch {
            if let previousData {
                try? keychain.set(previousData, key: dataKey)
            } else {
                try? keychain.remove(dataKey)
            }
            if let previousPassword {
                try? setString(previousPassword, key: passwordKey)
            } else {
                try? keychain.remove(passwordKey)
            }
            throw error
        }
    }

    public func hasImportedCertificatePassword(for serial: String) -> Bool {
        (try? keychain.getString("importedCertPassword_" + serial)) != nil
    }

    public func importedCertificatePassword(for serial: String) -> String? {
        try? keychain.getString("importedCertPassword_" + serial)
    }

    public func removeImportedCertificatePassword(for serial: String) throws {
        try keychain.remove("importedCertPassword_" + serial)
    }

'''
    s = replace(s, anchor, methods + anchor, 'Keychain imported certificate storage')
    write(keychain_path, s)
    print('  B1u2 patched: Keychain.swift')
else:
    print('  B1u2 already present:', keychain_path)

s = read(manager_path)
if 'TreeNB[B1u2]' not in s:
    s = replace(s, '''            try Keychain.shared.setSigningCertificate(p12Data, password: password)
            saveCertificate(cert)
            self.activeCertificate = ActiveSigningCertificate(certificate: cert, p12Data: p12Data, password: password)
''', '''            try Keychain.shared.setSigningCertificate(p12Data, password: password)
            try saveStoredCertificate(cert, p12Data: p12Data, password: password)
            self.activeCertificate = ActiveSigningCertificate(certificate: cert, p12Data: p12Data, password: password)
''', 'raw certificate activation')
    anchor = '    /// Sets active signing certificate in memory cache, encrypts and persists to Keychain.\n'
    methods = '''    // TreeNB[B1u2]: 读取单张证书的原始 p12；旧数据没有独立密码时兼容原序列号密码。
    public func getStoredSigningCertificate(for serialNumber: String) -> ActiveSigningCertificate? {
        if let active = activeCertificate, active.serialNumber == serialNumber {
            return active
        }
        guard let data = Keychain.shared[certificateSerial: serialNumber], data.isPKCS12 else {
            return nil
        }
        let password = Keychain.shared.hasImportedCertificatePassword(for: serialNumber)
            ? Keychain.shared.importedCertificatePassword(for: serialNumber)
            : getPassword(for: serialNumber)
        guard let certificate = try? Self.parse(data, password: password) else { return nil }
        return ActiveSigningCertificate(certificate: certificate, p12Data: data, password: password)
    }

    public func activateStoredCertificate(serialNumber: String) throws {
        guard let stored = getStoredSigningCertificate(for: serialNumber) else {
            throw NSError(domain: "TreeNB.CertificateManager", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "本地没有这张证书的可用私钥，请先导入 .p12。"])
        }
        try activateStoredCertificate(p12Data: stored.p12Data, password: stored.password)
    }

    public func importP12Certificate(_ data: Data, password: String?) throws -> ALTCertificate {
        let cert = try Self.parse(data, password: password)
        try saveStoredCertificate(cert, p12Data: data, password: password)
        return cert
    }

'''
    s = replace(s, anchor, methods + anchor, 'stored certificate lookup')
    s = replace(s, '                let savedPassword = getPassword(for: serialNumber)\n',
                '                let savedPassword = Keychain.shared.hasImportedCertificatePassword(for: serialNumber)\n'
                '                    ? Keychain.shared.importedCertificatePassword(for: serialNumber)\n'
                '                    : getPassword(for: serialNumber)\n',
                'local certificate password')
    s = replace(s, '(try? Self.parse(data, password: getPassword(for: serialNumber)))?.x509',
                '(try? Self.parse(data, password: Keychain.shared.hasImportedCertificatePassword(for: serialNumber)\n'
                '                    ? Keychain.shared.importedCertificatePassword(for: serialNumber)\n'
                '                    : getPassword(for: serialNumber)))?.x509',
                'X509 certificate password')
    s = replace(s, '''    public func setActiveCertificate(_ cert: ALTCertificate?) throws {
        if let cert = cert {
''', '''    public func setActiveCertificate(_ cert: ALTCertificate?) throws {
        // TreeNB[B1u2]: 同一序列号只更新门户元数据，原始 p12 和密码保持不变。
        if let cert = cert, let active = activeCertificate, active.serialNumber == cert.serialNumber {
            self.activeCertificate = ActiveSigningCertificate(certificate: cert, p12Data: active.p12Data, password: active.password)
            return
        }
        if let cert = cert {
''', 'active certificate raw preservation')
    old_save = '''    public func saveCertificate(_ cert: ALTCertificate) {
        debugLog("[CertificateManager] saveCertificate started for serial: \\(cert.serialNumber)")
        defer { debugLog("[CertificateManager] saveCertificate completed for serial: \\(cert.serialNumber)") }
\x20\x20\x20\x20\x20\x20\x20\x20
        do {
            let password = getPassword(for: cert)
            let p12Data = try Self.convert(cert, password: password)
            debugLog("[CertificateManager] p12Data generated, size: \\(p12Data.count)")
            Keychain.shared[certificateSerial: cert.serialNumber] = p12Data
            debugLog("[CertificateManager] Successfully saved p12 to keychain")
        } catch {
            debugLog("[CertificateManager] Failed to export/save p12 to keychain: \\(error)")
        }
\x20\x20\x20\x20\x20\x20\x20\x20
        let serials = getImportedCertificateSerials()
        if !serials.contains(cert.serialNumber) {
            var updatedSerials = serials
            updatedSerials.append(cert.serialNumber)
            setImportedCertificateSerials(updatedSerials)
        }
\x20\x20\x20\x20\x20\x20\x20\x20
        var metadataDict: [String: String] = getCertificateMetadata(for: cert.serialNumber) ?? [:]
        metadataDict["name"] = cert.name
        metadataDict["serialNumber"] = cert.serialNumber
        if let v = cert.machineIdentifier { metadataDict["machineIdentifier"] = v }
        if let v = cert.machineName { metadataDict["machineName"] = v }
        if let v = cert.requesterEmail { metadataDict["requesterEmail"] = v }
        setCertificateMetadata(metadataDict, for: cert.serialNumber)
    }
'''
    new_save = '''    public func saveCertificate(_ cert: ALTCertificate, preserveExistingP12: Bool = true) {
        debugLog("[CertificateManager] saveCertificate started for serial: \\(cert.serialNumber)")
        defer { debugLog("[CertificateManager] saveCertificate completed for serial: \\(cert.serialNumber)") }

        do {
            if preserveExistingP12, let stored = getStoredSigningCertificate(for: cert.serialNumber) {
                try saveStoredCertificate(cert, p12Data: stored.p12Data, password: stored.password)
            } else {
                let password = getPassword(for: cert)
                let p12Data = try Self.convert(cert, password: password)
                try saveStoredCertificate(cert, p12Data: p12Data, password: password)
            }
        } catch {
            debugLog("[CertificateManager] Failed to export/save p12 to keychain: \\(error)")
        }
    }

    private func saveStoredCertificate(_ cert: ALTCertificate, p12Data: Data, password: String?) throws {
        try Keychain.shared.setImportedCertificate(p12Data, password: password, for: cert.serialNumber)
        let serials = getImportedCertificateSerials()
        if !serials.contains(cert.serialNumber) {
            setImportedCertificateSerials(serials + [cert.serialNumber])
        }

        var metadataDict: [String: String] = getCertificateMetadata(for: cert.serialNumber) ?? [:]
        metadataDict["name"] = cert.name
        metadataDict["serialNumber"] = cert.serialNumber
        if let v = cert.machineIdentifier { metadataDict["machineIdentifier"] = v }
        if let v = cert.machineName { metadataDict["machineName"] = v }
        if let v = cert.requesterEmail { metadataDict["requesterEmail"] = v }
        setCertificateMetadata(metadataDict, for: cert.serialNumber)
    }
'''
    s = replace(s, old_save, new_save, 'saveCertificate')
    s = replace(s, '    public func saveX509Certificate(_ x509: ALTX509Certificate) {\n',
                '    public func saveX509Certificate(_ x509: ALTX509Certificate, replaceExistingP12: Bool = false) {\n',
                'X509 preservation API')
    s = replace(s, '''        if let derData = x509.data {
            debugLog("[CertificateManager] derData exists, size: \\(derData.count)")
            Keychain.shared[certificateSerial: x509.serialNumber] = derData
''', '''        if replaceExistingP12 || getStoredSigningCertificate(for: x509.serialNumber) == nil, let derData = x509.data {
            debugLog("[CertificateManager] derData exists, size: \\(derData.count)")
            Keychain.shared[certificateSerial: x509.serialNumber] = derData
            try? Keychain.shared.removeImportedCertificatePassword(for: x509.serialNumber)
''', 'X509 private key preservation')
    s = replace(s, '        Keychain.shared[certificateSerial: serialNumber] = nil\n',
                '        Keychain.shared[certificateSerial: serialNumber] = nil\n'
                '        try? Keychain.shared.removeImportedCertificatePassword(for: serialNumber)\n',
                'deleted certificate password cleanup')
    write(manager_path, s)
    print('  B1u2 patched: CertificateManager.swift')
else:
    print('  B1u2 already present:', manager_path)

s = read(vm_path)
if 'TreeNB[B1u2]' not in s:
    old = '''    func makeCertificateActive(_ certificate: ALTX509Certificate) {
        guard let signable = self.getSignableCertificate(for: certificate.serialNumber) else {
            self.errorMessage = "Cannot activate certificate: private key missing."
            return
        }
        do {
            try CertificateManager.shared.setActiveCertificate(signable)
            self.fetchActiveSerialNumber()
            self.alertMessage = "Active signing certificate replaced successfully."
            self.showAlert    = true
        } catch {
            self.errorMessage = "Failed to activate certificate: \\(error.localizedDescription)"
        }
    }
'''
    new = '''    // TreeNB[B1u2]: 切换直接使用已保存的原始 p12，不重新导出证书。
    func makeCertificateActive(_ certificate: ALTX509Certificate) {
        do {
            try CertificateManager.shared.activateStoredCertificate(serialNumber: certificate.serialNumber)
            self.fetchActiveSerialNumber()
            self.alertMessage = "已切换签名证书。后续安装和重签将使用这张证书；其他证书未被删除或吊销。"
            self.showAlert    = true
        } catch {
            self.errorMessage = "切换证书失败：\\(error.localizedDescription)"
        }
    }
'''
    s = replace(s, old, new, 'certificate activation view model')
    s = replace(s, '''    func getSignableCertificate(for serialNumber: String) -> ALTCertificate? {
        CertificateManager.shared.getSignableCertificate(for: serialNumber)
    }
''', '''    func getSignableCertificate(for serialNumber: String) -> ALTCertificate? {
        CertificateManager.shared.getSignableCertificate(for: serialNumber)
    }

    func getStoredSigningCertificate(for serialNumber: String) -> ActiveSigningCertificate? {
        CertificateManager.shared.getStoredSigningCertificate(for: serialNumber)
    }
''', 'stored certificate view model lookup')
    s = replace(s, '''    func hasPrivateKey(for cert: ALTX509Certificate) -> Bool {
        CertificateManager.shared.getSignableCertificate(for: cert.serialNumber) != nil
    }
''', '''    func hasPrivateKey(for cert: ALTX509Certificate) -> Bool {
        CertificateManager.shared.getStoredSigningCertificate(for: cert.serialNumber) != nil
    }
''', 'private key detection')
    s = replace(s, '''    func saveLocalCertificate(_ cert: ALTCertificate) {
''', '''    func saveLocalCertificate(_ cert: ALTCertificate, preserveExistingP12: Bool = true) {
''', 'local certificate preservation API')
    s = replace(s, '        CertificateManager.shared.saveCertificate(cert)\n',
                '        CertificateManager.shared.saveCertificate(cert, preserveExistingP12: preserveExistingP12)\n',
                'local certificate preservation call')
    s = replace(s, '                        saveLocalCertificate(altCert)\n',
                '                        try CertificateManager.shared.importP12Certificate(certData, password: lastUsedPassword)\n',
                'bulk p12 import with remembered password')
    s = replace(s, '                    saveLocalCertificate(altCert)\n',
                '                    try CertificateManager.shared.importP12Certificate(certData, password: nil)\n',
                'bulk p12 import without password')
    s = replace(s, '                saveLocalCertificate(altCert)\n',
                '                try CertificateManager.shared.importP12Certificate(certData, password: importPasswordInput)\n',
                'bulk p12 import with entered password')
    s = replace(s, '''            let signable = ALTCertificate(x509: cert, privateKey: key)
            saveLocalCertificate(signable)
''', '''            let signable = ALTCertificate(x509: cert, privateKey: key)
            saveLocalCertificate(signable, preserveExistingP12: false)
''', 'explicit private key replacement')
    s = replace(s, '        CertificateManager.shared.saveX509Certificate(cert)\n',
                '        CertificateManager.shared.saveX509Certificate(cert, replaceExistingP12: true)\n',
                'explicit private key removal')
    write(vm_path, s)
    print('  B1u2 patched: CertificatesViewModel.swift')
else:
    print('  B1u2 already present:', vm_path)

s = read(row_path)
if 'TreeNB[B1u2]' not in s:
    anchor = '''                (
                    Text("Keys: ").font(.system(size: 10))
                    + Text(hasPrivateKey ? "public + private" : "public").font(.system(size: 10))
                )
                .foregroundColor(.secondary)
'''
    addition = anchor + '''
                // TreeNB[B1u2]: 切换入口直接可见，不再要求用户发现左滑或长按。
                if hasPrivateKey && !isActive {
                    SwiftUI.Button { viewModel.makeCertificateActive(cert) } label: {
                        Label("使用此证书签名", systemImage: "checkmark.seal")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(.green)
                    .padding(.top, 4)
                }
'''
    s = replace(s, anchor, addition, 'visible certificate switch button')
    s = replace(s, 'Label("Activate", systemImage: "key.fill")',
                'Label("使用此证书签名", systemImage: "key.fill")', 'context menu label')
    write(row_path, s)
    print('  B1u2 patched: CertificateRowView.swift')
else:
    print('  B1u2 already present:', row_path)

s = read(active_path)
if 'TreeNB[B1u2]' not in s:
    anchor = '''            } else {
                Text(viewModel.team == nil
'''
    addition = '''                // TreeNB[B1u2]: 明确告诉用户可见切换入口，避免依赖隐藏手势。
                Text("可在下方证书列表点「使用此证书签名」切换。切换不会删除或吊销其他证书。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                Text(viewModel.team == nil
'''
    s = replace(s, anchor, addition, 'active certificate hint')
    write(active_path, s)
    print('  B1u2 patched: ActiveCertSectionView.swift')
else:
    print('  B1u2 already present:', active_path)

s = read(list_path)
if 'TreeNB[B1u2]' not in s:
    s = replace(s, 'Label("Deactivate", systemImage: "xmark.seal")',
                'Label("停用", systemImage: "xmark.seal")', 'swipe deactivate label')
    s = replace(s, 'Label("Activate", systemImage: "checkmark.seal")',
                'Label("使用", systemImage: "checkmark.seal")', 'swipe activate label')
    s = replace(s, '                            Label("停用", systemImage: "xmark.seal")\n',
                '                            // TreeNB[B1u2]: 左滑仅作为可见按钮的补充入口。\n'
                '                            Label("停用", systemImage: "xmark.seal")\n',
                'swipe deactivate marker')
    s = replace(s, '                                    Label("使用", systemImage: "checkmark.seal")\n',
                '                                    // TreeNB[B1u2]: 左滑仅作为可见按钮的补充入口。\n'
                '                                    Label("使用", systemImage: "checkmark.seal")\n',
                'swipe activate marker')
    write(list_path, s)
    print('  B1u2 patched: CertificatesListView.swift')
else:
    print('  B1u2 already present:', list_path)

s = read(import_path)
if 'TreeNB[B1u2]' not in s:
    s = replace(s, '''            let altCert = try CertificateManager.parse(account.certificateData, password: account.certificatePassword)
            try CertificateManager.shared.setActiveCertificate(altCert)
''', '''            // TreeNB[B1u2]: 账号备份恢复必须原样激活 p12 和原密码。
            try CertificateManager.shared.activateStoredCertificate(p12Data: account.certificateData, password: account.certificatePassword)
''', 'account backup raw import')
    s = replace(s, '''        let altCert = try CertificateManager.parse(account.certificateData, password: account.certificatePassword)
        try CertificateManager.shared.setActiveCertificate(altCert)
''', '''        // TreeNB[B1u2]: 调试导入同样不得重新导出证书。
        try CertificateManager.shared.activateStoredCertificate(p12Data: account.certificateData, password: account.certificatePassword)
''', 'debug account raw import')
    write(import_path, s)
    print('  B1u2 patched: ImportExport.swift')
else:
    print('  B1u2 already present:', import_path)

s = read(appleids_path)
if 'TreeNB[B1u2]' not in s:
    s = replace(s, '            try CertificateManager.shared.setActiveCertificate(best.certificate)\n',
                '            // TreeNB[B1u2]: 团队匹配成功后仍原样激活本地保存的证书。\n'
                '            try CertificateManager.shared.activateStoredCertificate(serialNumber: best.certificate.serialNumber)\n',
                'team certificate raw activation')
    write(appleids_path, s)
    print('  B1u2 patched: AppleIDsViewController.swift')
else:
    print('  B1u2 already present:', appleids_path)
PYB1U2

grep -q 'TreeNB\[B1u2\]' "$CERT_ROW" || { echo "FATAL[B1u2]: 可见证书切换按钮未写入" >&2; exit 2; }
grep -q 'activateStoredCertificate(serialNumber:' "$CERT_MANAGER_FILE" || { echo "FATAL[B1u2]: 原样证书切换未写入" >&2; exit 2; }
grep -q 'setImportedCertificate' "$KEYCHAIN_FILE" || { echo "FATAL[B1u2]: 单证书密码存储未写入" >&2; exit 2; }
ok "B1u2: 多证书可见切换，原始 p12 与密码独立保存"

# ---------------------------------------------------------------------------
# B1p. RemoteRP 主机身份持久化：让系统持续识别 TreeNB 这台可配对设备。
# ---------------------------------------------------------------------------
# 广播/M6 使用 pairing_file.identifier，但握手曾发送空 identifier；主机
# altIRK 也每次重配随机生成。现在握手、广播、M6 共用同一身份，并在广播前
# 把长期密钥与 host altIRK 写入稳定文件，配对成功后回写设备侧 altIRK。
IDVG="$SSS/Dependencies/minimuxer/DeviceGateway/idevice/IdeviceGateway.swift"
PAIR_MGMT="$SSS/SideStore/Views/Settings/Advanced/PairingFile/PairingFileManagementView.swift"
[ -f "$IDVG" ] || { echo "FATAL[B1p]: 缺少 $IDVG" >&2; exit 2; }
python3 - "$IDVG" "$PAIR_MGMT" <<'PYB1P'
import sys
idvg_path, pair_mgmt_path = sys.argv[1:]

s = open(idvg_path, encoding='utf-8').read()
if 'TreeNB[B1p]' not in s:
    old = '''        var hostAltIrk = [UInt8](repeating: 0, count: 16)

        verboseLog("[IdeviceGateway] startWirelessPair() calling pairable_host_prepare...")
        let prepareErr = pairable_host_prepare(
            hostName,
            hostModel,
            false,
            &handle,
            &serviceIdC,
            &txtData,
            &txtLen,
            &hostAltIrk
        )'''
    new = '''        var hostAltIrk = [UInt8](repeating: 0, count: 16)
        // TreeNB[B1p]: 稳定身份文件与最终按设备命名的配对文件分开保存。
        let identityOutPath = resolveFinalPairingPath(
            outPath: outPath,
            peerName: hostName,
            peerModel: hostModel,
            resolveFileName: { _, _ in "TreeNB_Host_Identity.plist" }
        )

        verboseLog("[IdeviceGateway] startWirelessPair() preparing persistent pairable host identity...")
        let prepareErr = identityOutPath.withCString { identityPath in
            pairable_host_prepare_with_file(
                hostName,
                hostModel,
                false,
                identityPath,
                &handle,
                &serviceIdC,
                &txtData,
                &txtLen,
                &hostAltIrk
            )
        }'''
    if s.count(old) != 1:
        raise SystemExit(f'FATAL[B1p]: prepare anchor count {s.count(old)}')
    s = s.replace(old, new, 1)

    old = '''        let acceptor = try TCPAcceptor()
        verboseLog("[IdeviceGateway] startWirelessPair() bound listening socket on port \\(acceptor.port), invoking onReady")'''
    new = '''        guard !identifier.isEmpty, txtRecords["identifier"] == identifier else {
            debugLog("[IdeviceGateway] startWirelessPair() service identifier mismatch")
            throw IdeviceGatewayError(.serviceError, reason: "Pairable host identity mismatch")
        }

        let acceptor = try TCPAcceptor()
        verboseLog("[IdeviceGateway] startWirelessPair() bound listening socket on port \\(acceptor.port), invoking onReady")'''
    if s.count(old) != 1:
        raise SystemExit(f'FATAL[B1p]: TXT identity anchor count {s.count(old)}')
    s = s.replace(old, new, 1)

    old = '''        return try finalizeAndSavePairedDevice(
            rpf: pairedRpf,
            hostName: peerName,
            hostModel: peerModel,
            outPath: finalOutPath,
            fallbackUdid: peerUdid ?? identifier,
            initialAltIrk: hostAltIrk
        )'''
    new = '''        // TreeNB[B1p]: 成功握手后先把设备 altIRK 写回稳定身份，再保存展示用文件。
        _ = try finalizeAndSavePairedDevice(
            rpf: pairedRpf,
            hostName: peerName,
            hostModel: peerModel,
            outPath: identityOutPath,
            fallbackUdid: peerUdid ?? identifier,
            initialAltIrk: hostAltIrk
        )

        return try finalizeAndSavePairedDevice(
            rpf: pairedRpf,
            hostName: peerName,
            hostModel: peerModel,
            outPath: finalOutPath,
            fallbackUdid: peerUdid ?? identifier,
            initialAltIrk: hostAltIrk
        )'''
    if s.count(old) != 1:
        raise SystemExit(f'FATAL[B1p]: paired save anchor count {s.count(old)}')
    s = s.replace(old, new, 1)

    old = '''        var altIrkHex = initialAltIrk?.map { String(format: "%02x", $0) }.joined() ?? ""
        var pairedUdid = ""
        var parsedPairingFile: (any PairingFile)? = nil'''
    new = '''        var hostAltIrkHex = initialAltIrk?.map { String(format: "%02x", $0) }.joined() ?? ""
        var deviceAltIrkHex = ""
        var pairingIdentifier = ""
        var parsedPairingFile: (any PairingFile)? = nil'''
    if s.count(old) != 1:
        raise SystemExit(f'FATAL[B1p]: identity logging anchor count {s.count(old)}')
    s = s.replace(old, new, 1)
    old = '''                pairedUdid = plist["identifier"] as? String ?? ""
                if let altIrkData = plist["alt_irk"] as? Data {
                    altIrkHex = altIrkData.map { String(format: "%02x", $0) }.joined()
                }
                verboseLog("[IdeviceGateway] finalizeAndSavePairedDevice() parsed pairedUdid: \\(pairedUdid), altIrkHex length: \\(altIrkHex.count)")'''
    new = '''                pairingIdentifier = plist["identifier"] as? String ?? ""
                if let hostAltIrkData = plist["host_alt_irk"] as? Data {
                    hostAltIrkHex = hostAltIrkData.map { String(format: "%02x", $0) }.joined()
                }
                if let altIrkData = plist["alt_irk"] as? Data {
                    deviceAltIrkHex = altIrkData.map { String(format: "%02x", $0) }.joined()
                }
                verboseLog("[IdeviceGateway] finalizeAndSavePairedDevice() pairingIdentifier: \\(pairingIdentifier), hostAltIrk length: \\(hostAltIrkHex.count), deviceAltIrk length: \\(deviceAltIrkHex.count)")'''
    if s.count(old) != 1:
        raise SystemExit(f'FATAL[B1p]: altIRK logging anchor count {s.count(old)}')
    s = s.replace(old, new, 1)
    open(idvg_path, 'w', encoding='utf-8').write(s)
    print('  B1p patched: IdeviceGateway.swift')
else:
    print('  B1p already present: IdeviceGateway.swift')

s = open(pair_mgmt_path, encoding='utf-8').read()
if 'TreeNB[B1p]' not in s:
    replacements = [
        ('Are you sure you want to delete this pairing file? This will remove the pairing credentials for **\\(proto.rawValue)**.',
         '这只会删除 TreeNB 本地保存的配对文件，不会移除 iPhone 系统里的配对记录。若要取消配对，请前往「设置 → 隐私与安全性 → 开发者模式」，在配对设备列表中选择 TreeNB 并取消配对。'),
        ('This will delete all stored pairing files (both **Lockdown** and **Remote Pairing**). You will need to re-pair or re-import a pairing file and restart openSSS.',
         '这只会删除 TreeNB 本地保存的 Lockdown 和 Remote Pairing 文件，不会取消 iPhone 系统里的配对记录。取消系统配对请前往「设置 → 隐私与安全性 → 开发者模式」。'),
        ('Resetting pairing files removes stored Lockdown and Remote Pairing credentials. You will need to re-pair or re-import a pairing file and restart openSSS.',
         '这里删除的只是 TreeNB 本地配对文件。iPhone 系统里的 TreeNB 配对记录仍在「设置 → 隐私与安全性 → 开发者模式 → 配对设备」中；需要彻底解除时，请在那里选择 TreeNB 并取消配对。'),
    ]
    for old, new in replacements:
        if s.count(old) != 1:
            raise SystemExit(f'FATAL[B1p]: pairing help anchor count {s.count(old)}')
        s = s.replace(old, new, 1)
    s = s.replace('    private var managementSection: some View {',
                  '    // TreeNB[B1p]: 本地文件删除不等于系统取消配对。\n    private var managementSection: some View {', 1)
    open(pair_mgmt_path, 'w', encoding='utf-8').write(s)
    print('  B1p patched: PairingFileManagementView.swift')
else:
    print('  B1p already present: PairingFileManagementView.swift')
PYB1P
grep -q 'pairable_host_prepare_with_file' "$IDVG" || { echo "FATAL[B1p]: 持久身份 FFI 未写入" >&2; exit 2; }
grep -q 'TreeNB_Host_Identity.plist' "$IDVG" || { echo "FATAL[B1p]: 稳定身份文件未写入" >&2; exit 2; }
grep -q 'TreeNB\[B1p\]' "$PAIR_MGMT" || { echo "FATAL[B1p]: 系统取消配对说明未写入" >&2; exit 2; }
ok "B1p: RemoteRP 广播/握手/M6 身份一致，重配复用主机 altIRK"

# B1t. Minimuxer FFI 生命周期串行化：修重签 AFC 堆损坏 / malloc abort
# ---------------------------------------------------------------------------
# 21:45 .ips 的证据是 libmalloc "pointer being freed was not allocated"，
# 崩溃发生在 _realloc（Rust AfcPacket::serialize 扩容）而非 Swift 数组。
# 上游 withFFIDispatch 默认 queue.async 到 .global()，同一 gateway 的多次
# FFI 调用可并发；invalidateConnection() 又能从任意队列直接 adapter_free /
# rsd_handshake_free。AFC 写入尚未返回时隧道被释放，Rust 侧就会操作已释放内存。
# Vec 预分配只能少扩容一次，不能修复句柄生命周期。这里同时做三件事：
#   ① 每个 IdeviceGateway 用独占串行 FFI 队列；
#   ② 所有 FFI 操作与 invalidateConnection 共用递归锁，内部重连不死锁，
#      外部失效会等当前操作完成再释放句柄；
#   ③ stop 只 cleanup 一次，不再 super.stop() 二次 cleanup；
#      补齐 TCP provider / 临时 pairing file 的失败路径释放。
IDVG="$SSS/Dependencies/minimuxer/DeviceGateway/idevice/IdeviceGateway.swift"
[ -f "$IDVG" ] || { echo "FATAL[B1t]: 缺少 $IDVG" >&2; exit 2; }
python3 - "$IDVG" <<'PYB1T'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'com.treenb.idevice.ffi' not in s:
    anchor = '    private var pairingFile: OpaquePointer? = nil\n'
    if anchor not in s:
        raise SystemExit('FATAL[B1t]: pairingFile 锚点缺失')
    s = s.replace(anchor, '''    // TreeNB[B1t]: 同一 gateway 的所有 FFI 调用串行，失效操作不得并发释放句柄。
    private let gatewayFFIQueue = DispatchQueue(label: "com.treenb.idevice.ffi")
    private let gatewayFFILock = NSRecursiveLock()

    private func withGatewayFFI<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withFFIDispatch(on: gatewayFFIQueue) {
            self.gatewayFFILock.lock()
            defer { self.gatewayFFILock.unlock() }
            return try body()
        }
    }

''' + anchor, 1)
    old = '''    public override func invalidateConnection() {
        debugLog("[IdeviceGateway] invalidateConnection() called - clearing stale adapter and handshake")
        locationStateLock.lock()
'''
    new = '''    public override func invalidateConnection() {
        gatewayFFILock.lock()
        defer { gatewayFFILock.unlock() }
        debugLog("[IdeviceGateway] invalidateConnection() called - clearing stale adapter and handshake")
        locationStateLock.lock()
'''
    if old not in s:
        raise SystemExit('FATAL[B1t]: invalidateConnection 锚点缺失')
    s = s.replace(old, new, 1)
    old = '''    public override func stop() async throws {
        try await withFFIDispatch {
            self.cleanup()
        }
        try await super.stop()
    }
'''
    new = '''    public override func stop() async throws {
        try await withGatewayFFI {
            self.cleanup()
        }
    }
'''
    if old not in s:
        raise SystemExit('FATAL[B1t]: stop 锚点缺失')
    s = s.replace(old, new, 1)
    import re
    pairing_pattern = re.compile(
        r'(        guard let tempPairingFile = tempPairingFile else \{\n'
        r'            throw IdeviceGatewayError\(\.connectionFailed, reason: "Temporary pairing file was nil"\)\n'
        r'        \}\n)'
        r'([\s\S]*?)'
        r'(        var providerToFree: OpaquePointer\? = provider\n)'
    )
    def pairing_owner(match):
        return (
            match.group(1)
            + '\n        // TreeNB[B1t]: provider 创建失败或返回 nil 时仍由本函数释放配对文件；\n'
            + '        // 只有 provider 成功创建后才把所有权交给 provider。\n'
            + '        var providerOwnsPairingFile = false\n'
            + '        defer {\n'
            + '            if !providerOwnsPairingFile {\n'
            + '                idevice_pairing_file_free(tempPairingFile)\n'
            + '            }\n'
            + '        }\n'
            + match.group(2)
            + '        providerOwnsPairingFile = true\n'
            + match.group(3)
        )
    s, pairing_count = pairing_pattern.subn(pairing_owner, s)
    if pairing_count != 2:
        raise SystemExit(f'FATAL[B1t]: TCP provider 临时配对文件锚点数量异常: {pairing_count}')
    s = s.replace('try await withFFIDispatch {', 'try await withGatewayFFI {')
    open(p, 'w', encoding='utf-8').write(s)
    print('  B1t patched: IdeviceGateway.swift (serial FFI + pairing-file failure cleanup)')
PYB1T
grep -q 'private let gatewayFFIQueue' "$IDVG" || { echo "FATAL[B1t]: FFI 串行化补丁未写入" >&2; exit 2; }
! grep -q 'try await withFFIDispatch {' "$IDVG" || { echo "FATAL[B1t]: 仍有未串行化 FFI 调用" >&2; exit 2; }
! grep -q '^        defer { idevice_pairing_file_free(tempPairingFile) }' "$IDVG" || { echo "FATAL[B1t]: pairing file 所有权释放路径错误" >&2; exit 2; }
[ "$(grep -c 'idevice_pairing_file_free(tempPairingFile)' "$IDVG")" -eq 2 ] || { echo "FATAL[B1t]: pairing file 创建失败释放不完整" >&2; exit 2; }
ok "B1t: Minimuxer 每网关串行 FFI + 句柄生命周期修复"

# B1x. 重签/换 id 安装提示中文化：明确「安装这步自动关闭不是闪退」
# ---------------------------------------------------------------------------
# 用户反馈重签/换 id/重装到安装这步“秒闪退”。真机无新崩溃日志，且上游文案
# 原文就是 "will terminate SideStore" —— 这是 iOS 覆盖安装自身的正常行为。
# 之前是英文，用户看成闪退。改成中文并把原因说清楚。
python3 - "$RESIGN_VC" <<'PYB1X'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'TreeNB[B1x]' not in s:
    old = 'let paragraph2 = NSLocalizedString("This reinstallation registers the new signature with the OS and will terminate SideStore. You can reopen SideStore immediately once reinstallation is completed.", comment: "")'
    new = '''// TreeNB[B1x]: iOS 覆盖安装自身必定终止进程；说清楚不是闪退。
    let paragraph2 = NSLocalizedString("安装这一步会把新签名写入系统，TreeNB 会自动关闭——这是 iOS 的正常行为，不是闪退。等桌面上的图标出现后重新打开即可。", comment: "")'''
    if old not in s:
        raise SystemExit('FATAL[B1x]: 重签说明文案锚点缺失')
    s = s.replace(old, new, 1)
    open(p, 'w', encoding='utf-8').write(s)
    print('  B1x patched: 重签安装提示中文化')
PYB1X
grep -q 'TreeNB\[B1x\]' "$RESIGN_VC" \
  || { echo "FATAL[B1x]: 重签安装提示未写入" >&2; exit 2; }
ok "B1x: 重签安装终止提示改为中文，明确不是闪退"

# B1y. 启动期 CoreLocation 断言：禁用/音频模式不得初始化定位服务
# ---------------------------------------------------------------------------
# 23:22 .ips：ensureBackgroundServicesStarted → BackgroundAudioService.start()
# → BackgroundLocationService.shared（dispatch_once）→ CLLocationManager 断言。
# 除音频 start 外，Manager.stop() 在禁用定位模式时也会访问 shared，照样触发初始化。
# 因此 Manager 必须真正惰性持有定位服务；后台定位标志只在用户已选定位且授权后开启。
B1Y_AUDIO="$SSS/SideStore/Core/BackgroundServices/BackgroundAudioService.swift"
B1Y_LOC="$SSS/SideStore/Core/BackgroundServices/BackgroundLocationService.swift"
B1Y_MGR="$SSS/SideStore/Core/BackgroundServices/BackgroundService.swift"
python3 - "$B1Y_AUDIO" "$B1Y_LOC" "$B1Y_MGR" <<'PYB1Y'
import sys
audio_path, loc_path, manager_path = sys.argv[1:]

s = open(audio_path, encoding='utf-8').read()
if 'TreeNB[B1y]' not in s:
    old = '''    public func start() -> Bool {
        BackgroundLocationService.shared.stop()
'''
    new = '''    public func start() -> Bool {
        // TreeNB[B1y]: 音频保活不初始化 CoreLocation。
        print("TreeNB[B1y]: audio keepalive, no CoreLocation init")
'''
    if old not in s:
        raise SystemExit('FATAL[B1y]: BackgroundAudioService.start 锚点缺失')
    s = s.replace(old, new, 1)
    open(audio_path, 'w', encoding='utf-8').write(s)
    print('  B1y patched: BackgroundAudioService.start')

s = open(loc_path, encoding='utf-8').read()
if 'TreeNB[B1y]' not in s:
    old = '        self.manager.allowsBackgroundLocationUpdates = true\n'
    new = '''        // TreeNB[B1y]: 延迟到用户真正启用定位保活且已授权后再设置。
        print("TreeNB[B1y]: location service init without background flag")
'''
    if old not in s:
        raise SystemExit('FATAL[B1y]: allowsBackgroundLocationUpdates 锚点缺失')
    s = s.replace(old, new, 1)
    old = '''        } else if status == .authorizedAlways || status == .authorizedWhenInUse {
            startLocationUpdates()
        }
'''
    new = '''        } else if status == .authorizedAlways || status == .authorizedWhenInUse {
            manager.allowsBackgroundLocationUpdates = true
            startLocationUpdates()
        } else {
            runningState = false
            return false
        }
'''
    if old not in s:
        raise SystemExit('FATAL[B1y]: 定位授权启动锚点缺失')
    s = s.replace(old, new, 1)
    old = '''                    self.startLocationUpdates()
'''
    new = '''                    self.manager.allowsBackgroundLocationUpdates = true
                    self.startLocationUpdates()
'''
    if old not in s:
        raise SystemExit('FATAL[B1y]: 授权回调启动锚点缺失')
    s = s.replace(old, new, 1)
    open(loc_path, 'w', encoding='utf-8').write(s)
    print('  B1y patched: BackgroundLocationService lazy background updates')

s = open(manager_path, encoding='utf-8').read()
if 'TreeNB[B1y]' not in s:
    old = '''    public static var shared: any BackgroundService {
        service(for: UserDefaults.standard.backgroundServiceMode)
    }

    public static func service(for mode: BackgroundServiceMode) -> any BackgroundService {
        switch mode {
        case .audio:
            return BackgroundAudioService.shared
        case .location:
            return BackgroundLocationService.shared
        }
    }

    public static func stop() {
        shared.stop()
    }
'''
    new = '''    private static let audioService = BackgroundAudioService.shared
    private static var locationService: BackgroundLocationService?

    public static var shared: any BackgroundService {
        service(for: UserDefaults.standard.backgroundServiceMode)
    }

    public static func service(for mode: BackgroundServiceMode) -> any BackgroundService {
        switch mode {
        case .audio:
            return audioService
        case .location:
            if let locationService { return locationService }
            let service = BackgroundLocationService.shared
            locationService = service
            return service
        }
    }

    public static func stop() {
        // TreeNB[B1y]: 停止操作不得为了 stop 而创建定位服务。
        switch UserDefaults.standard.backgroundServiceMode {
        case .audio: audioService.stop()
        case .location: locationService?.stop()
        }
    }
'''
    if old not in s:
        raise SystemExit('FATAL[B1y]: BackgroundServiceManager 惰性服务锚点缺失')
    s = s.replace(old, new, 1)
    old = '''    public static func switchTo(mode: BackgroundServiceMode) {
        shared.stop()
'''
    new = '''    public static func switchTo(mode: BackgroundServiceMode) {
        stop()
'''
    if old not in s:
        raise SystemExit('FATAL[B1y]: BackgroundServiceManager.switchTo 锚点缺失')
    s = s.replace(old, new, 1)
    open(manager_path, 'w', encoding='utf-8').write(s)
    print('  B1y patched: BackgroundServiceManager lazy location service')
PYB1Y
for f in "$B1Y_AUDIO" "$B1Y_LOC" "$B1Y_MGR"; do
  grep -q 'TreeNB\[B1y\]' "$f" || { echo "FATAL[B1y]: 保活补丁未写入 $f" >&2; exit 2; }
done
ok "B1y: 禁用/音频模式不初始化 CoreLocation，定位模式按需启用"

# B1c. SceneDelegate：把小组件深链接入 TNBDeepLinkRouter（真机 bug 修复）
# ---------------------------------------------------------------------------
# 现象：点小组件里的容器 App，只进 openSSS 界面，不启动对应 guest。
# 根因：TNBDeepLinkRouter.shared.handle(url:) 从未被任何地方调用；上游
# SceneDelegate 两处 URL 入口（冷启动 willConnectTo / 热启动 openURLContexts）
# 都只调 openSSS 的 URLHandler，TreeNB 深链被完全忽略。
# 修法：两处 URLHandler.shared.handle 之前先交给 TNBDeepLinkRouter，处理了就 return。
# router 内部直接调 LCEngineEntry.launchGuestApp（写 selected + 重启进程 →
# main.swift 接管进 guest），不依赖冷启动时尚未注册的 UI 观察者。
SCENEDELEGATE="$SSS/AltStore/SceneDelegate.swift"
if [ -f "$SCENEDELEGATE" ]; then
  python3 - "$SCENEDELEGATE" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
orig = s

ROUTE = '''        if TNBDeepLinkRouter.shared.handle(url: context.url) { return }
'''

# 入口 1：冷启动 willConnectTo —— 只在 urlContexts.first 分支内插入。
cold_old = '''        if let context = connectionOptions.urlContexts.first
        {
            URLHandler.shared.handle(context.url)
        }'''
cold_new = '''        if let context = connectionOptions.urlContexts.first
        {
''' + ROUTE + '''            URLHandler.shared.handle(context.url)
        }'''
if 'TNBDeepLinkRouter.shared.handle' not in s:
    if cold_old not in s:
        sys.stderr.write('FATAL[B1c]: 冷启动 URL 锚点(connectionOptions.urlContexts)未找到\n')
        sys.exit(2)
    s = s.replace(cold_old, cold_new, 1)

# 入口 2：热启动 openURLContexts。
warm_old = '''        guard let context = URLContexts.first else { return }
        debugLog("[SceneDelegate] scene(_:openURLContexts:) called with URL: \\(context.url)")
        URLHandler.shared.handle(context.url)'''
warm_new = '''        guard let context = URLContexts.first else { return }
        debugLog("[SceneDelegate] scene(_:openURLContexts:) called with URL: \\(context.url)")
''' + ROUTE + '''        URLHandler.shared.handle(context.url)'''
if s.count('TNBDeepLinkRouter.shared.handle') < 1:
    # 若上面 cold 已插入则这里只补 warm（用计数区分）
    pass
if warm_old in s and 'TNBDeepLinkRouter.shared.handle' not in warm_old:
    # 只有当 warm 分支还没有 ROUTE 时插入：定位 warm_old 最后一次出现的 handle
    # 用更精确的方式：若整体只有 1 处 ROUTE（cold），才给 warm 加。
    if s.count(ROUTE) == 1:
        s = s.replace(warm_old, warm_new, 1)

if s != orig:
    open(p, 'w', encoding='utf-8').write(s)
    print('  SceneDelegate.swift: 已接入 TNBDeepLinkRouter（冷启动 + 热启动两处）')
else:
    print('  SceneDelegate.swift: 深链路由已存在（幂等）')
PY
  # 硬校验：必须恰好两处接入（冷 + 热）
  cnt=$(grep -c 'TNBDeepLinkRouter.shared.handle' "$SCENEDELEGATE" || true)
  if [ "$cnt" -lt 2 ]; then
    echo "FATAL[B1c]: SceneDelegate 深链路由注入不足（找到 $cnt 处，期望 >=2）" >&2
    exit 2
  fi
  ok "SceneDelegate.swift: 小组件深链已接入（冷/热启动共 $cnt 处），校验通过"
else
  echo "FATAL[B1c]: 缺少 $SCENEDELEGATE，无法接入小组件深链" >&2
  exit 2
fi

# B2. Widget bundle：只保留 TreeNB 自己的两个 widget，清掉 SideStore 残留。
#   跟随系统版 TreeLaunchWidget + 全透版 TreeClearWidget。
#   残留（AppDetailWidget/IconLockScreenWidget/TextLockScreenWidget/
#   ActiveAppsWidget/PairingCodeLiveActivity）全部移除，不再出现在添加小组件页。
WB="$SSS/AltWidget/AltWidgetBundle.swift"
if [ -f "$WB" ]; then
  python3 - "$WB" <<'PY'
import sys, re
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
# 1) 清掉 SideStore 残留 widget 注册（整行，含缩进与空行）
for name in ['AppDetailWidget()', 'IconLockScreenWidget()', 'TextLockScreenWidget()',
             'ActiveAppsWidget()', 'PairingCodeLiveActivity()']:
    s = re.sub(r'^\s*' + re.escape(name) + r'\s*$\n?', '', s, flags=re.M)
# 移除可能残留的 if #available(iOS 16.1, *) { PairingCode... } 空壳块
s = re.sub(r'\n?\s*if #available\(iOS 16\.1, \*\) \{\s*\n\s*\}\s*\n?', '\n', s)
# 2) 确保两个 TreeNB widget 都在 body 里，且顺序：跟随系统 → 全透
if 'TreeLaunchWidget()' not in s:
    s = re.sub(r'(var body:\s*some Widget\s*\{\s*)',
               r'\1        TreeLaunchWidget()\n        TreeClearWidget()\n        TreeDaysWidget()\n', s, count=1)
else:
    if 'TreeClearWidget()' not in s:
        s = s.replace('TreeLaunchWidget()', 'TreeLaunchWidget()\n        TreeClearWidget()', 1)
    if 'TreeDaysWidget()' not in s:
        s = s.replace('TreeLaunchWidget()', 'TreeLaunchWidget()\n        TreeDaysWidget()', 1)
open(p, 'w', encoding='utf-8').write(s)
print('  AltWidgetBundle.swift: 已清理残留 widget, 保留 TreeLaunch/TreeClear/TreeDays')
PY
else
  warn "AltWidgetBundle.swift 未改（文件缺失）"
fi

# B3. 把 TreeNB 新增源码拷贝进上游树（让 xcodegen 能统一编译，避免重复 target 源）
log "C. 挂载 TreeNB 适配源码到上游树"
mkdir -p "$SSS/AltStore/TreeNB/Container" "$SSS/AltStore/TreeNB/Routing" "$SSS/AltWidget/TreeNB"
copy_source() {
  local source target target_dir="${!#}"
  while [ "$#" -gt 1 ]; do
    source="$1"
    shift
    [ -f "$source" ] || { echo "FATAL[B3]: 缺少适配源码 $source" >&2; exit 3; }
    target="$target_dir/${source##*/}"
    cp "$source" "$target_dir/" || { echo "FATAL[B3]: 无法复制 $source" >&2; exit 3; }
    cmp -s "$source" "$target" || { echo "FATAL[B3]: 适配源码校验失败 $target" >&2; exit 3; }
  done
}
copy_source "$ROOT"/Sources/Container/*.swift "$SSS/AltStore/TreeNB/Container/"
# WidgetSettings.swift 需要 TNBWidgetStore/TNBWidgetSnapshot 等数据模型（定义在
# TreeWidgetBridge.swift）。该文件只 import Foundation/UIKit/Security，无 WidgetKit 依赖，
# 挂进主 App 与 Widget 两个 target 各编一份（不同 module，不冲突）。
copy_source "$ROOT/Sources/Widget/TreeWidgetBridge.swift" "$SSS/AltStore/TreeNB/Container/"
copy_source "$ROOT"/Sources/Routing/*.swift "$SSS/AltStore/TreeNB/Routing/"
# SideStore.debugLog 兼容层（上游把它当 module 限定调用，单包后 module 不存在）。
# 注意：不再复制 location_simulation_stubs.c —— IDevice 现已用带 location_simulation
# 的自编译产物（见 build_idevice.sh / A6），再编 C 桩会 duplicate symbol。
copy_source "$ROOT/Sources/Compat/SideStoreCompat.swift" "$SSS/AltStore/TreeNB/"
# 共享 iOS 15 兼容导航容器挂到主 App 源码树根
copy_source "$ROOT/Sources/UI/AdaptiveNavigation.swift" "$SSS/AltStore/TreeNB/"
copy_source "$ROOT"/Sources/Widget/*.swift "$SSS/AltWidget/TreeNB/"
# LC 引擎桥接层挂进 LiveContainer 源码树（framework target 从这里编译）
mkdir -p "$LC/LiveContainer/TreeNBBridge/include"
copy_source "$ROOT/Sources/Bridge/LCEngineEntry.m" "$LC/LiveContainer/TreeNBBridge/"
copy_source "$ROOT"/Sources/Bridge/include/* "$LC/LiveContainer/TreeNBBridge/include/"
# Spike 探针也挂进主 App（DEBUG 门禁）
copy_source "$ROOT"/Sources/Spike/*.swift "$SSS/AltStore/TreeNB/"
ok "适配源码已挂载（Container/Routing/Widget/Bridge/Spike/HuskyUI）"

# ---------------------------------------------------------------------------
# C2. 安卓 APK 入口（在「树🌲应用」Tab 的加号里）
# ---------------------------------------------------------------------------
# 入口现已直接写在 Sources/Container/ContainerRootView.swift（经 C1 源码挂载进主 target）：
# 容器页右上角加号 → confirmationDialog「安装 IPA / 安装安卓 APK」→ 弹出 HuskyAPKView。
# 之前误挂在开放侧载页 AppsViewController（=「树🌲侧载」Tab），已移除——APK 属于容器/应用页，
# 与用户心智一致。此处不再 patch 上游任何文件，仅做存在性校验。
log "校验安卓 APK 入口（树🌲应用 Tab 加号）"
grep -q 'showAPK' "$ROOT/Sources/Container/ContainerRootView.swift" \
  || { echo "FATAL[Husky]: ContainerRootView 缺少 showAPK 状态，APK 入口丢失" >&2; exit 3; }
grep -q '安装安卓 APK' "$ROOT/Sources/Container/ContainerRootView.swift" \
  || { echo "FATAL[Husky]: ContainerRootView 缺少 APK 菜单项" >&2; exit 3; }
grep -q 'HuskyAPKView()' "$ROOT/Sources/Container/ContainerRootView.swift" \
  || { echo "FATAL[Husky]: ContainerRootView 未挂载 HuskyAPKView" >&2; exit 3; }
ok "安卓 APK 入口已在树🌲应用 Tab 加号（已校验）"

# ---------------------------------------------------------------------------
# C2.5 TreeNB 自更新身份锁：同 bundle ID、同 Team 覆盖安装
# ---------------------------------------------------------------------------
log "注入 TreeNB 自更新身份锁"
python3 - \
  "$SSS/AltStore/Core/Protocols/AppProtocol.swift" \
  "$SSS/AltStore/Managing Apps/AppManager.swift" \
  "$SSS/SideStore/Core/Operations/OperationContexts.swift" \
  "$SSS/SideStore/Core/Operations/PipelineRunner.swift" \
  "$SSS/SideStore/Core/Operations/PipelineOperations/UserCustomizationOperation.swift" \
  "$SSS/SideStore/Core/Operations/PipelineOperations/FetchProvisioningProfilesOperation.swift" \
  "$SSS/SideStore/Core/Operations/PipelineOperations/ResignAppOperation.swift" \
  "$SSS/SideStore/Core/Operations/PipelineOperations/InstallAppOperation.swift" \
  "$SSS/AltStore/Shell/AboutViewController.swift" <<'PYSELF'
import sys

paths = sys.argv[1:]

def patch(path, replacements, marker):
    s = open(path, encoding='utf-8').read()
    if marker in s:
        return
    for old, new in replacements:
        if old not in s:
            sys.stderr.write(f'FATAL[SelfUpdate]: {path} 缺少锚点\n{old}\n')
            sys.exit(3)
        s = s.replace(old, new, 1)
    open(path, 'w', encoding='utf-8').write(s)

patch(paths[0], [(
'''    public var storeApp: StoreApp?
\x20\x20\x20\x20
    public init(name: String, bundleIdentifier: String, url: URL?, storeApp: StoreApp?)''',
'''    public var storeApp: StoreApp?
    public var isTreeNBSelfUpdate: Bool = false

    public init(name: String, bundleIdentifier: String, url: URL?, storeApp: StoreApp?)''')], 'isTreeNBSelfUpdate')

patch(paths[1], [(
r'''    func install(_ target: InstallTarget,
                 presentingViewController: UIViewController? = nil,
                 dbBackgroundContext: NSManagedObjectContext? = nil,
                 context: StandaloneOperationContext? = nil,
                 completionHandler: @escaping (Result<InstalledApp, Error>) -> Void) -> RefreshGroup
    {
        debugLog("[AppManager] install() called for target: \(target)")
        let pipelineHandler = self.makePipelineHandler(presentingViewController: presentingViewController)
        let dbContext = self.getValidDbContext(dbBackgroundContext ?? context?.dbBackgroundContext)

        let app = self.resolveApp(for: target)''',
r'''    func install(_ target: InstallTarget,
                 presentingViewController: UIViewController? = nil,
                 dbBackgroundContext: NSManagedObjectContext? = nil,
                 context: StandaloneOperationContext? = nil,
                 isTreeNBSelfUpdate: Bool = false,
                 completionHandler: @escaping (Result<InstalledApp, Error>) -> Void) -> RefreshGroup
    {
        debugLog("[AppManager] install() called for target: \(target)")
        let pipelineHandler = self.makePipelineHandler(presentingViewController: presentingViewController)
        let dbContext = self.getValidDbContext(dbBackgroundContext ?? context?.dbBackgroundContext)

        var app = self.resolveApp(for: target)
        if isTreeNBSelfUpdate {
            var anyApp = (app as? AnyApp) ?? AnyApp(from: app)
            anyApp.isTreeNBSelfUpdate = true
            app = anyApp
        }''')], 'isTreeNBSelfUpdate: Bool = false')

patch(paths[2], [(
'''    var isStoreUpdate: Bool = false
    var targetAppBundle: ALTApplication?''',
'''    var isStoreUpdate: Bool = false
    var isTreeNBSelfUpdate: Bool = false
    var requiredFinalBundleIdentifier: String?
    var requiredTeamIdentifier: String?
    var targetAppBundle: ALTApplication?'''), (
'''    var targetBundleIdentifier: String { customBundleIdentifier ?? bundleIdentifier }''',
'''    var targetBundleIdentifier: String { requiredFinalBundleIdentifier ?? customBundleIdentifier ?? bundleIdentifier }''')], 'requiredFinalBundleIdentifier')

patch(paths[3], [(
'''        context.groupOperationsCount = operationsCount''',
'''        context.groupOperationsCount = operationsCount

        if let app = operation.app as? AnyApp, app.isTreeNBSelfUpdate {
            let profileData = try Data(contentsOf: Bundle.main.provisioningProfileURL)
            let profile = try ProvisioningProfile(data: profileData)
            guard profile.bundleIdentifier == Bundle.Info.activeBundleIdentifier,
                  !profile.teamIdentifier.isEmpty else {
                throw OperationError.invalidParameters("TreeNB self-update identity does not match the current provisioning profile.")
            }
            context.isTreeNBSelfUpdate = true
            context.requiredFinalBundleIdentifier = Bundle.Info.activeBundleIdentifier
            context.requiredTeamIdentifier = profile.teamIdentifier
            context.customBundleIdentifier = nil
            context.appendTeamID = false
        }''')], 'requiredFinalBundleIdentifier = Bundle.Info.activeBundleIdentifier')

patch(paths[4], [(
'''        if context.isStoreUpdate {
            debugLog("[UserCustomizationOperation] Store app update button clicked; skipping customization modal.")''',
'''        if context.isStoreUpdate || context.isTreeNBSelfUpdate {
            debugLog("[UserCustomizationOperation] Update clicked; skipping customization modal.")''')], 'context.isStoreUpdate || context.isTreeNBSelfUpdate')

patch(paths[5], [(
r'''        if let overrideProfile = self.context.overrideProvisioningProfile {
            self.debugLog("[FetchProvisioningProfiles] Using override provisioning profile '\(overrideProfile.name)' (\(overrideProfile.uuid)) for \(effectiveBundleId)")''',
r'''        if let overrideProfile = self.context.overrideProvisioningProfile {
            if self.context.isTreeNBSelfUpdate {
                guard overrideProfile.bundleIdentifier == self.context.requiredFinalBundleIdentifier,
                      overrideProfile.teamIdentifier == self.context.requiredTeamIdentifier else {
                    throw OperationError.invalidParameters("TreeNB self-update provisioning profile identity mismatch.")
                }
            }
            self.debugLog("[FetchProvisioningProfiles] Using override provisioning profile '\(overrideProfile.name)' (\(overrideProfile.uuid)) for \(effectiveBundleId)")'''), (
r'''        let team = try await AuthManager.shared.getAuthenticatedTeam()
        self.debugLog("[FetchProvisioningProfiles] Executing for app \(targetAppBundle.bundleIdentifier), targetBundleID: \(effectiveBundleId), team: \(team.identifier), useMainProfile: \(self.context.useMainProfile)")''',
r'''        let team = try await AuthManager.shared.getAuthenticatedTeam()
        if self.context.isTreeNBSelfUpdate {
            guard team.identifier == self.context.requiredTeamIdentifier,
                  let requiredBundleID = self.context.requiredFinalBundleIdentifier,
                  effectiveBundleId == requiredBundleID else {
                throw OperationError.invalidParameters("TreeNB self-update team or bundle identifier mismatch.")
            }
        }
        self.debugLog("[FetchProvisioningProfiles] Executing for app \(targetAppBundle.bundleIdentifier), targetBundleID: \(effectiveBundleId), team: \(team.identifier), useMainProfile: \(self.context.useMainProfile)")'''), (
'''        let parentID: String
        if let preferredBundleID = await self.getPreferredBundleID(for: targetAppBundle, team: team) {
            parentID = preferredBundleID
        } else if self.context.appendTeamID {''',
'''        let parentID: String
        if let requiredBundleID = self.context.requiredFinalBundleIdentifier {
            guard self.context.isTreeNBSelfUpdate,
                  requiredBundleID == Bundle.Info.activeBundleIdentifier,
                  team.identifier == self.context.requiredTeamIdentifier else {
                throw OperationError.invalidParameters("TreeNB self-update identity lock rejected provisioning request.")
            }
            parentID = requiredBundleID
        } else if let preferredBundleID = await self.getPreferredBundleID(for: targetAppBundle, team: team) {
            parentID = preferredBundleID
        } else if self.context.appendTeamID {''')], 'TreeNB self-update identity lock rejected')

patch(paths[6], [(
r'''        let team = try await AuthManager.shared.getAuthenticatedTeam()
        guard
            let appBundle = self.context.targetAppBundle,
            let profiles = self.context.provisioningProfiles,
            let certificate = self.context.targetSigningCertificate
        else {
            throw OperationError.invalidParameters("ResignAppOperation.main: " +
                                                   "self.context.targetAppBundle or " +
                                                   "self.context.provisioningProfiles or " +
                                                   "self.context.targetSigningCertificate is nil")
        }''',
r'''        let team = try await AuthManager.shared.getAuthenticatedTeam()
        guard
            let appBundle = self.context.targetAppBundle,
            let profiles = self.context.provisioningProfiles,
            let certificate = self.context.targetSigningCertificate
        else {
            throw OperationError.invalidParameters("ResignAppOperation.main: " +
                                                   "self.context.targetAppBundle or " +
                                                   "self.context.provisioningProfiles or " +
                                                   "self.context.targetSigningCertificate is nil")
        }
        if self.context.isTreeNBSelfUpdate {
            guard team.identifier == self.context.requiredTeamIdentifier,
                  self.context.targetBundleIdentifier == Bundle.Info.activeBundleIdentifier,
                  profiles.values.allSatisfy({ ($0.bundleIdentifier == Bundle.Info.activeBundleIdentifier || $0.bundleIdentifier.hasPrefix(Bundle.Info.activeBundleIdentifier + ".")) && $0.teamIdentifier == team.identifier }) else {
                throw OperationError.invalidParameters("TreeNB self-update signing identity mismatch.")
            }
        }'''), (
r'''        guard let resignedAppBundle = ALTApplication(fileURL: resignedAppURL) else {
            throw OperationError.invalidApp(reason: "Could not load resigned app bundle at '\(resignedAppURL.lastPathComponent)'")
        }''',
r'''        guard let resignedAppBundle = ALTApplication(fileURL: resignedAppURL) else {
            throw OperationError.invalidApp(reason: "Could not load resigned app bundle at '\(resignedAppURL.lastPathComponent)'")
        }
        if self.context.isTreeNBSelfUpdate {
            guard resignedAppBundle.bundleIdentifier == self.context.requiredFinalBundleIdentifier,
                  resignedAppBundle.bundleIdentifier == Bundle.Info.activeBundleIdentifier else {
                throw OperationError.invalidParameters("TreeNB self-update produced a different bundle identifier; installation aborted.")
            }
        }''')], 'TreeNB self-update produced a different bundle identifier')

patch(paths[7], [(
'''            let isSelfReinstall = !isDifferentSideStore &&
                                   installedApp.storeApp?.bundleIdentifier.range(of: Bundle.Info.appbundleIdentifier) != nil''',
'''            // TreeNB[C3]: a downloaded self-update has no storeApp; lock its installed identity.
            let isSelfReinstall = !isDifferentSideStore &&
                                   (self.context.isTreeNBSelfUpdate ||
                                    resignedAppBundle.bundleIdentifier == Bundle.Info.activeBundleIdentifier ||
                                    self.context.targetBundleIdentifier == Bundle.Info.appbundleIdentifier ||
                                    installedApp.storeApp?.bundleIdentifier.range(of: Bundle.Info.appbundleIdentifier) != nil)''')], 'self.context.isTreeNBSelfUpdate ||')

patch(paths[8], [(
'''    private enum Row: Int, CaseIterable
    {
        case licenses
        case repository
    }''',
'''    private enum Row: Int, CaseIterable
    {
        case update
        case licenses
        case repository
    }'''), (
'''        let position: ShellCardPosition = indexPath.row == 0 ? .top : .bottom
        cell.configureCardBackground(position: position)

        switch Row(rawValue: indexPath.row)
        {
        case .licenses:''',
'''        let position: ShellCardPosition
        if indexPath.row == 0 {
            position = .top
        } else if indexPath.row == Row.allCases.count - 1 {
            position = .bottom
        } else {
            position = .middle
        }
        cell.configureCardBackground(position: position)

        switch Row(rawValue: indexPath.row)
        {
        case .update:
            cell.configure(
                iconSystemName: "arrow.down.circle", iconTint: ShellTheme.accentColor,
                title: "更新树 App")
        case .licenses:'''), (
'''        switch Row(rawValue: indexPath.row)
        {
        case .licenses:
            navigationController?.pushViewController(ComponentLicensesViewController(), animated: true)''',
'''        switch Row(rawValue: indexPath.row)
        {
        case .update:
            let updateView = TNBAppUpdateView()
            let hostingController = ShellHostingController(rootView: updateView)
            if #available(iOS 15.0, *) {
                hostingController.sheetPresentationController?.detents = [.large()]
            }
            present(hostingController, animated: true)
        case .licenses:
            navigationController?.pushViewController(ComponentLicensesViewController(), animated: true)''')], 'title: "更新树 App"')
PYSELF
ok "TreeNB 自更新身份锁已注入"

# ---------------------------------------------------------------------------
# C3. TreeNB 在线更新与配对状态补充
# ---------------------------------------------------------------------------
for source in TNBAppUpdate.swift TNBAppUpdateView.swift; do
  [ -f "$ROOT/Sources/Container/$source" ] \
    || { echo "FATAL[Update]: 缺少 $source" >&2; exit 3; }
done
grep -q 'case update' "$SSS/AltStore/Shell/AboutViewController.swift" \
  || { echo "FATAL[Update]: 关于页缺少更新入口" >&2; exit 3; }
grep -q 'TNBAppUpdateView()' "$SSS/AltStore/Shell/AboutViewController.swift" \
  || { echo "FATAL[Update]: 更新页面未挂载" >&2; exit 3; }
if grep -q 'showAppUpdate' "$TOOLBAR"; then
  echo "FATAL[Update]: 容器首页不应再保留 TreeNB 更新入口" >&2
  exit 3
fi

PAIRING_MODEL="$SSS/SideStore/Views/Settings/Advanced/PairingFile/PairingFileManagementViewModel.swift"
WIRELESS_SERVICE="$SSS/Dependencies/minimuxer/Sources/Services/WirelessPairService.swift"
INSTALL_OPERATION="$SSS/SideStore/Core/Operations/PipelineOperations/InstallAppOperation.swift"
for source in "$PAIRING_MODEL" "$WIRELESS_SERVICE" "$INSTALL_OPERATION"; do
  [ -f "$source" ] || { echo "FATAL[Update]: 缺少配对/安装源码 $source" >&2; exit 3; }
done
python3 - "$PAIRING_MODEL" "$WIRELESS_SERVICE" "$INSTALL_OPERATION" <<'PYC3'
import sys

pairing_path, wireless_path, install_path = sys.argv[1:]

p = pairing_path
s = open(p, encoding='utf-8').read()
old = '''    public func refresh() {
        activeProtocol = PairingFileManager.shared.activeProtocol
        preferredProtocol = PairingFileManager.shared.preferredProtocol
    }
'''
new = '''    public func refresh() {
        let manager = PairingFileManager.shared
        // TreeNB[C3]: before minimuxer starts, show the same protocol the installer tries first.
        let runtimeProtocol = manager.activeProtocol
        if runtimeProtocol == .unknown {
            activeProtocol = [manager.preferredProtocol, manager.persistedActiveProtocol]
                .compactMap { $0 }
                .first(where: { manager.hasPairingFile(for: $0) }) ?? .unknown
        } else {
            activeProtocol = runtimeProtocol
        }
        preferredProtocol = manager.preferredProtocol
    }
'''
if 'TreeNB[C3]' not in s:
    if old not in s:
        raise SystemExit('FATAL[Update]: PairingFileManagementViewModel.refresh 锚点未找到')
    s = s.replace(old, new, 1)
    open(p, 'w', encoding='utf-8').write(s)

p = wireless_path
s = open(p, encoding='utf-8').read()
old = '''        stopAdvertising()
        let service = NetService(
'''
new = '''        stopAdvertising()
        // TreeNB[C3]: UUID remains the Bonjour instance identity; only the
        // human-readable TXT brand is normalized for TreeNB's pairing UI.
        var txt = txt
        txt["name"] = Data(MinimuxerConstants.defaultHostName.utf8)
        let service = NetService(
'''
if 'TreeNB[C3]' not in s:
    if old not in s:
        raise SystemExit('FATAL[Update]: WirelessPairService.startAdvertising 锚点未找到')
    s = s.replace(old, new, 1)
    open(p, 'w', encoding='utf-8').write(s)

p = install_path
s = open(p, encoding='utf-8').read()
old = '''            let isSelfReinstall = !isDifferentSideStore &&
                                   installedApp.storeApp?.bundleIdentifier.range(of: Bundle.Info.appbundleIdentifier) != nil
'''
new = '''            // TreeNB[C3]: a downloaded self-update has no storeApp; match the explicit target instead.
            let isSelfReinstall = !isDifferentSideStore &&
                                   (self.context.targetBundleIdentifier == Bundle.Info.appbundleIdentifier ||
                                    installedApp.storeApp?.bundleIdentifier.range(of: Bundle.Info.appbundleIdentifier) != nil)
'''
if 'TreeNB[C3]' not in s:
    if old not in s:
        raise SystemExit('FATAL[Update]: InstallAppOperation.isSelfReinstall 锚点未找到')
    s = s.replace(old, new, 1)
    open(p, 'w', encoding='utf-8').write(s)
PYC3
for source in "$PAIRING_MODEL" "$WIRELESS_SERVICE" "$INSTALL_OPERATION"; do
  grep -q 'TreeNB\[C3\]' "$source" \
    || { echo "FATAL[Update]: C3 补丁未写入 $source" >&2; exit 4; }
done
ok "在线更新入口、Lockdown 持久状态、配对品牌 TXT 与自更新识别已就绪"

# ---------------------------------------------------------------------------
# D. 身份归一：bundle id / App Group（报告 §3.6）
# ---------------------------------------------------------------------------
log "D. 身份归一（bundle id / App Group / URL scheme）"
while read -r f; do
  sed -i '' 's/com\.kdt\.livecontainer\.treeWidget/com.openssai.app.treeWidget/g' "$f" 2>/dev/null || \
  sed -i 's/com\.kdt\.livecontainer\.treeWidget/com.openssai.app.treeWidget/g' "$f"
done < <(grep -rl "com.kdt.livecontainer.treeWidget" "$LC/TreeWidget" 2>/dev/null || true)
ok "Widget Keychain service 已归一为 com.openssai.app.treeWidget"

# ---------------------------------------------------------------------------
# E1. 全 App 液态玻璃（导航栏 + Tab 栏）
# ---------------------------------------------------------------------------
# 只改控件层，符合 HIG——玻璃不进内容层。
# v1 用 swizzling 往 bar 里插自定义 UIVisualEffectView，真机穿模（blur 盖住
# 大标题/内容）且 appearance 被清空后没有玻璃。v2 改用系统
# UIBarAppearance.backgroundEffect = .systemUltraThinMaterial：由 UINavigationBar /
# UITabBar 自己管理背景 blur，层级正确，iOS13~27 都有真实动态毛玻璃。
# 用 marker 幂等，锚点精确匹配，找不到直接 FATAL（不静默失败）。
log "E1. 全 App 玻璃拟态（导航栏 + Tab 栏）"
SHELL_GLASS="$SSS/AltStore/Shell/ShellTabBarController.swift"
if [ -f "$SHELL_GLASS" ]; then
  python3 - "$SHELL_GLASS" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
orig = s
changes = []

# 1) 导航栏：系统 appearance 自带毛玻璃背景，标题/按钮层级不受影响
a_nav = '''        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = ShellTheme.background
        appearance.shadowColor = .clear
'''
b_nav = '''        // TREENB_GLASS_THEME_V2: 用系统 backgroundEffect 生成毛玻璃背景；
        // 不再手动插 UIVisualEffectView（v1 会穿模盖住大标题与内容）。
        let appearance = GlassChrome.makeNavigationAppearance()
'''
if 'TREENB_GLASS_THEME_V2' not in s:
    if a_nav not in s:
        sys.stderr.write('FATAL[Glass]: 导航栏背景锚点未找到，上游结构已变\n')
        sys.exit(2)
    s = s.replace(a_nav, b_nav, 1)
    changes.append('导航栏玻璃')

    # 2) Tab 栏：在 viewDidLoad 的 tabBar.tintColor 后注入系统毛玻璃 appearance
    a_tab = '''        tabBar.tintColor = ShellTheme.accentColor

        NotificationCenter.default.addObserver(
'''
    b_tab = '''        tabBar.tintColor = ShellTheme.accentColor

        // TREENB_GLASS_THEME_V2: 系统 backgroundEffect 毛玻璃，层级正确不穿模。
        tabBar.standardAppearance = GlassChrome.makeTabBarAppearance()
        if #available(iOS 15.0, *) {
            tabBar.scrollEdgeAppearance = tabBar.standardAppearance
        }
        tabBar.isTranslucent = true

        NotificationCenter.default.addObserver(
'''
    if a_tab not in s:
        sys.stderr.write('FATAL[Glass]: Tab 栏 tintColor 锚点未找到\n')
        sys.exit(3)
    s = s.replace(a_tab, b_tab, 1)
    changes.append('Tab 栏玻璃')

    open(p, 'w', encoding='utf-8').write(s)
    print('  ShellTabBarController.swift: ' + '；'.join(changes))
else:
    print('  ShellTabBarController.swift: 已含 TREENB_GLASS_THEME_V2，跳过')
PY
  # 硬校验：v2 marker 必须落地，且不透明背景/手动插子视图必须已移除
  grep -q 'TREENB_GLASS_THEME_V2' "$SHELL_GLASS" \
    || { echo "FATAL[Glass]: v2 玻璃主题 marker 未注入" >&2; exit 4; }
  grep -q 'GlassChrome.makeNavigationAppearance()' "$SHELL_GLASS" \
    || { echo "FATAL[Glass]: 导航栏未使用 GlassChrome v2 appearance" >&2; exit 4; }
  if grep -q 'appearance.configureWithOpaqueBackground()' "$SHELL_GLASS"; then
    echo "FATAL[Glass]: 导航栏仍为不透明背景，玻璃化失败" >&2; exit 5
  fi
  ok "全 App 玻璃主题已注入（导航栏 + Tab 栏）"
else
  warn "ShellTabBarController.swift 未找到，跳过玻璃主题"
fi

# E1.2 进程入口安装玻璃 swizzler（覆盖模态导航控制器等所有 bar）。
log "E1.2 进程入口安装 GlassChrome"
MAIN_GLASS="$SSS/AltStore/main.swift"
if [ -f "$MAIN_GLASS" ]; then
  python3 - "$MAIN_GLASS" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'GlassChrome.install()' not in s:
    anchor = 'UIApplicationMain(\n'
    if anchor not in s:
        sys.stderr.write('FATAL[Glass]: main.swift 缺少 UIApplicationMain 锚点\n')
        sys.exit(6)
    s = s.replace(anchor, 'GlassChrome.install()\n\n' + anchor, 1)
    open(p, 'w', encoding='utf-8').write(s)
    print('  main.swift: 已注入 GlassChrome.install()')
else:
    print('  main.swift: GlassChrome.install() 已存在')
PY
  grep -q 'GlassChrome.install()' "$MAIN_GLASS" \
    || { echo "FATAL[Glass]: GlassChrome.install() 未注入 main.swift" >&2; exit 7; }
  ok "GlassChrome 已挂到进程入口"
else
  echo "FATAL[Glass]: 缺少 $MAIN_GLASS" >&2
  exit 8
fi


# B1k（仅保留文案归一）。2026-11-27 12:25 修正。
# ---------------------------------------------------------------------------
# 真机反馈：覆盖更新后进 OnboardingView 看到 Welcome to openSSS。
# 根因：OnboardingView.swift 的 NSLocalizedString key 从未被品牌补丁覆盖（只改了 .strings value）。
# 修法：OnboardingView.swift 全部 openSSS key → 🌲TreeNB。
#
# 【已撤销】原 B1k ①「跳过引导页」：把 `if !hasCompletedOnboarding` 改成 `if false && ...`
#   会导致新装包 finishLaunching() 命中 `if !hasCompletedOnboarding { ... return }` 早退，
#   永远不调用 transitionToMainInterface() → 卡在 SplashView「正在启动…」。
#   0419 的引导页在全屏窗口下按钮可点，回退到 0419 行为即可，不再跳过。
# 【已撤销】原 B1k ③「frame 全屏兜底」：恢复 0419 窗口行为。
LOGVC="$SSS/AltStore/LaunchViewController.swift"
ONBOARD="$SSS/SideStore/Views/Onboarding/OnboardingView.swift"

# ② OnboardingView.swift 文案归一（key 本身必须改，改 .strings value 无效）。
if [ -f "$ONBOARD" ]; then
  python3 - "$ONBOARD" <<'PY4'
import sys
p=sys.argv[1]; s=open(p,encoding='utf-8').read()
reps=[
 ('Welcome to openSSS','Welcome to 🌲TreeNB'),
 ('connects openSSS to','connects 🌲TreeNB to'),
 ('openSSS uses a pairing file','🌲TreeNB uses a pairing file'),
 ('openSSS communicates with','🌲TreeNB communicates with'),
 ('openSSS requires an Apple ID','🌲TreeNB requires an Apple ID'),
 ('openSSS setup is complete','🌲TreeNB setup is complete'),
 ('You can enter openSSS,','You can enter 🌲TreeNB,'),
 ('Open openSSS','Open 🌲TreeNB'),
]
for a,b in reps: s=s.replace(a,b)
open(p,'w',encoding='utf-8').write(s)
print('  OnboardingView.swift: 8 处 openSSS → 🌲TreeNB（B1k）')
PY4
  if grep -q 'openSSS' "$ONBOARD"; then
    echo "FATAL[B1k]: OnboardingView.swift 仍残留 openSSS" >&2; exit 12
  fi
  ok "B1k: OnboardingView 文案已全部归一"
else
  warn "B1k: 未找到 $ONBOARD，跳过文案归一"
fi

# ---------------------------------------------------------------------------
# C4. 【2026-12-13】续签后到期日不刷新修复
#
# 症状：TreeNB 给自己续签后系统日期恢复为 +7 天，但退后台再进仍显示续签前
# 的剩余天数或"已过期"。
# 根因：DatabaseManager 的 reconcileSelfFromSelfBinary() 先从新签名二进制
# 读出正确的新到期日写进数据库；但紧随其后的"防倒退"逻辑只要发现 profile
# creationDate 早于缓存 refreshedDate，就把 expirationDate 一起回滚成旧值。
# 给自己续签时新 profile 的 creationDate 可能不比缓存新（系统签名/本地签名
# 时间倒挂），于是正确的新到期日被误判为倒退、被撤销。
# 修法：到期日回滚加一道闸——只有当新到期日确实早于缓存到期日（真倒退）时
# 才回滚。续签的新日期更晚/相等，保留新值。refreshedDate 的防倒退逻辑不变。
# 影响面：仅到期日写回；真·旧包覆盖仍回滚；其他 App/扩展/玻璃/widget 不动。
# ---------------------------------------------------------------------------
log "C4. 续签后到期日不刷新修复（DatabaseManager 回滚闸门）"
DBM="$SSS/AltStore/Core/Model/DatabaseManager/DatabaseManager.swift"
if [ -f "$DBM" ]; then
  python3 - "$DBM" <<'PYC4' || { echo "FATAL[C4]: 到期日回滚闸门补丁失败" >&2; exit 14; }
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'TREENB_C4_EXPIRY_GUARD' in s:
    print('  DatabaseManager.swift: C4 已注入（幂等），跳过')
    sys.exit(0)
old = '''                installedApp.refreshedDate = cachedRefreshedDate
                installedApp.expirationDate = cachedExpirationDate
'''
new = '''                installedApp.refreshedDate = cachedRefreshedDate
                // TREENB_C4_EXPIRY_GUARD: 到期日只在"真倒退"时回滚。
                // 给自己续签后新到期日晚于缓存值，必须保留（否则退后台重进
                // 又显示旧的剩余天数/已过期）。只有新值更早才回滚。
                if installedApp.expirationDate < cachedExpirationDate {
                    installedApp.expirationDate = cachedExpirationDate
                }
'''
if old not in s:
    raise SystemExit('未找到 expirationDate 回滚锚点，上游结构已变')
s = s.replace(old, new, 1)
open(p, 'w', encoding='utf-8').write(s)
print('  DatabaseManager.swift: 到期日回滚闸门已注入（C4）')
PYC4
  grep -q 'TREENB_C4_EXPIRY_GUARD' "$DBM" || { echo "FATAL[C4]: 校验失败" >&2; exit 14; }
  ok "C4: 续签后到期日不刷新修复已注入"
else
  warn "C4: 未找到 $DBM，跳过（检查上游路径）"
fi

# ---------------------------------------------------------------------------
# D1. 待安装队列剔除"当前 App 自己"的 IPA。
# 用户常从电脑侧载 TreeNB 自己的 IPA，不经过 App 内 installPending，
# pending 条目没有成功回调清理，会永远挂在"待安装"列表。
# 在 loadIndex() 里加对账：bundle id 等于当前 App（含 team 后缀）的条目
# 直接剔除并删除残留 ipa/icon 文件。
# 注意：依赖锁目录 upstream/openSSS 里不能直接改文件（prepare 会拒绝），
# 所以必须在 patch 阶段注入。
# ---------------------------------------------------------------------------
PENDING="$SSS/AltStore/Shell/PendingIPAStore.swift"
if [ -f "$PENDING" ]; then
python3 - "$PENDING" <<'PYD1'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'TREENB_D1_SELF_IPA_PRUNE' in s:
    print('  PendingIPAStore.swift: D1 已注入（幂等），跳过')
    sys.exit(0)
old = '''        let existing = decoded.filter { FileManager.default.fileExists(atPath: ipaURL(for: $0).path) }
'''
new = '''        var existing = decoded.filter { FileManager.default.fileExists(atPath: ipaURL(for: $0).path) }

        // TREENB_D1_SELF_IPA_PRUNE: an IPA for the app already running
        // (TreeNB itself) must never sit in the 待安装 queue. Users often
        // sideload TreeNB's own IPA from a computer, bypassing installPending()
        // so the success callback never removes the pending entry.
        // Bundle.main.bundleIdentifier is the one app we can identify
        // without private APIs.
        if let installedID = Bundle.main.bundleIdentifier
        {
            let isSelf: (PendingIPA) -> Bool = { item in
                item.bundleIdentifier == installedID
                    || item.bundleIdentifier.hasPrefix(installedID + ".")
            }
            if existing.contains(where: isSelf)
            {
                for item in decoded.filter(isSelf)
                {
                    try? FileManager.default.removeItem(at: ipaURL(for: item))
                    try? FileManager.default.removeItem(at: directoryURL.appendingPathComponent(item.iconFileName))
                }
                existing.removeAll(where: isSelf)
            }
        }
'''
if old not in s:
    raise SystemExit('未找到 loadIndex 的 existing 锚点，上游结构已变')
s = s.replace(old, new, 1)
open(p, 'w', encoding='utf-8').write(s)
print('  PendingIPAStore.swift: 待安装剔除自身 IPA 对账已注入（D1）')
PYD1
  grep -q 'TREENB_D1_SELF_IPA_PRUNE' "$PENDING" || { echo "FATAL[D1]: 校验失败" >&2; exit 15; }
  ok "D1: 待安装队列剔除自身 IPA 修复已注入"
else
  warn "D1: 未找到 $PENDING，跳过（检查上游路径）"
fi

# D2. #5 复合配对文件 ambiguous 修复（iloader / SideKite Pair 导出含双协议凭证）
PFILE="$ROOT/upstream/openSSS/Dependencies/minimuxer/Common/PairingFile.swift"
if [ -f "$PFILE" ]; then
python3 - "$PFILE" <<'PYD2'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'TREENB_D2_COMPOSITE_PAIRING' in s:
    print('  PairingFile.swift: D2 已注入'); sys.exit(0)
old = '''        if hasRemoteRP && hasLockdown {
            throw PairingError.ambiguous("The pairing file contains credentials for both Remote Pairing and Lockdown protocols. Specify a preferred protocol to resolve ambiguity.")
        }'''
new = '''        if hasRemoteRP && hasLockdown {
            // TREENB_D2_COMPOSITE_PAIRING: iloader / SideKite Pair 导出的复合配对文件
            // 同时含 RPPairing 与 Lockdown 凭证。TreeNB 默认走经典 lockdown 直连，
            // 不再抛 ambiguous 导致无法导入（用户无需手工拆 plist）。
            return .lockdown
        }'''
if old not in s:
    raise SystemExit('未找到 validatePairingFile 的 ambiguous 锚点，上游结构已变')
s = s.replace(old, new, 1)
open(p, 'w', encoding='utf-8').write(s)
print('  PairingFile.swift: 复合配对文件默认 .lockdown 已注入（D2）')
PYD2
  grep -q 'TREENB_D2_COMPOSITE_PAIRING' "$PFILE" || { echo "FATAL[D2]: 校验失败" >&2; exit 16; }
  ok "D2: 复合配对文件 ambiguous 修复已注入"
else
  warn "D2: 未找到 $PFILE，跳过"
fi

# D3. #3 证书到期死锁（refresh 无条件 willResign=false → 临期强制重签）
PIPE="$ROOT/upstream/openSSS/SideStore/Core/Operations/PipelineExecutor.swift"
if [ -f "$PIPE" ]; then
python3 - "$PIPE" <<'PYD3'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'TREENB_D3_CERT_EXPIRY_GUARD' in s:
    print('  PipelineExecutor.swift: D3 已注入'); sys.exit(0)
old = '''            case .verifyCertificate:
                loggerType = VerifyCertificateOperation.self
                var willResign = true
                if case .refresh = appOperation { willResign = false }'''
new = '''            case .verifyCertificate:
                loggerType = VerifyCertificateOperation.self
                var willResign = true
                if case .refresh = appOperation {
                    // TREENB_D3_CERT_EXPIRY_GUARD: 证书/profile 临期(<=2天)强制重签，
                    // 避免 refresh 永不重签导致证书到期后 TreeNB 本体打不开的死锁。
                    let expiry = context.installedApp?.expirationDate ?? (appOperation.app as? InstalledApp)?.expirationDate
                    let remaining = expiry?.timeIntervalSinceNow ?? (7 * 24 * 3600)
                    willResign = remaining <= (2 * 24 * 3600)
                }'''
if old not in s:
    raise SystemExit('未找到 verifyCertificate 的 willResign 锚点，上游结构已变')
s = s.replace(old, new, 1)
open(p, 'w', encoding='utf-8').write(s)
print('  PipelineExecutor.swift: 证书临期强制重签已注入（D3）')
PYD3
  grep -q 'TREENB_D3_CERT_EXPIRY_GUARD' "$PIPE" || { echo "FATAL[D3]: 校验失败" >&2; exit 17; }
  ok "D3: 证书到期死锁修复已注入"
else
  warn "D3: 未找到 $PIPE，跳过"
fi

# D4. #4 重签本体后已签名 app 不显示（换 bundle id → 新容器数据库空）
INSTALL_OP="$ROOT/upstream/openSSS/SideStore/Core/Operations/PipelineOperations/InstallAppOperation.swift"
APP_DELEGATE="$ROOT/upstream/openSSS/AltStore/AppDelegate.swift"
if [ -f "$INSTALL_OP" ] && [ -f "$APP_DELEGATE" ]; then
python3 - "$INSTALL_OP" "$APP_DELEGATE" <<'PYD4'
import sys
p1, p2 = sys.argv[1], sys.argv[2]
s1 = open(p1, encoding='utf-8').read()
s2 = open(p2, encoding='utf-8').read()
if 'TREENB_D4_RESIGN_LIST_RESTORE' in s1 and 'TREENB_D4_RESIGN_LIST_RESTORE' in s2:
    print('  D4 已注入'); sys.exit(0)
old1 = '''            let isDifferentSideStore = Self.isDifferentSideStoreContainer(installedApp, resignedAppBundle)
            if isDifferentSideStore {'''
new1 = '''            let isDifferentSideStore = Self.isDifferentSideStoreContainer(installedApp, resignedAppBundle)
            if isDifferentSideStore {
                // TREENB_D4_RESIGN_LIST_RESTORE: 重签本体换 bundle id 时会新建空数据库容器，
                // 先把当前容器全部 active InstalledApp 序列化到 App Group 供新容器启动恢复。
                if let appGroup = Bundle.main.altstoreAppGroup,
                   let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) {
                    let ctx = DatabaseManager.shared.viewContext
                    let apps = InstalledApp.fetch(InstalledApp.activeAppsFetchRequest(), in: ctx)
                    let list: [[String: Any]] = apps.compactMap { app in
                        guard let data = app.serialize(format: .json),
                              let dict = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else { return nil }
                        return dict
                    }
                    let out = containerURL.appendingPathComponent("StagedSelfReinstallApps.json")
                    let payload: [String: Any] = ["lastBundlePath": Bundle.main.bundlePath, "apps": list]
                    if let data = try? JSONSerialization.data(withJSONObject: payload, options: []) {
                        try? data.write(to: out)
                        self.debugLog("[TREENB_D4] wrote \\(list.count) active apps to StagedSelfReinstallApps.json")
                    }
                }'''
if old1 not in s1:
    raise SystemExit('D4 锚点1未命中，上游结构已变')
s1 = s1.replace(old1, new1, 1)

old2 = '''        let jsonURL = containerURL.appendingPathComponent("StagedSelfReinstall.json")
        guard FileManager.default.fileExists(atPath: jsonURL.path) else {'''
new2 = '''        let jsonURL = containerURL.appendingPathComponent("StagedSelfReinstall.json")
        if !FileManager.default.fileExists(atPath: jsonURL.path) {
            // TREENB_D4_RESIGN_LIST_RESTORE: 重签本体换 bundle id 后从 App Group 恢复全量已安装列表
            let listURL = containerURL.appendingPathComponent("StagedSelfReinstallApps.json")
            defer { try? FileManager.default.removeItem(at: listURL) }
            if let data = try? Data(contentsOf: listURL),
               let obj = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any],
               let lastPath = obj["lastBundlePath"] as? String,
               lastPath != Bundle.main.bundlePath,
               let apps = obj["apps"] as? [[String: Any]] {
                let context = DatabaseManager.shared.persistentContainer.newBackgroundContext()
                context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
                context.performAndWait {
                    for app in apps {
                        if let appData = try? JSONSerialization.data(withJSONObject: app, options: []),
                           (try? InstalledApp.deserialize(from: appData, format: .json, context: context)) != nil {}
                    }
                    try? context.save()
                }
                debugLog("[TREENB_D4] restored \\(apps.count) installed apps after self resign")
            }
            return
        }
        guard FileManager.default.fileExists(atPath: jsonURL.path) else {'''
if old2 not in s2:
    raise SystemExit('D4 锚点2未命中，上游结构已变')
s2 = s2.replace(old2, new2, 1)
open(p1, 'w', encoding='utf-8').write(s1)
open(p2, 'w', encoding='utf-8').write(s2)
print('  D4: InstallAppOperation + AppDelegate 已注入')
PYD4
  grep -q 'TREENB_D4_RESIGN_LIST_RESTORE' "$INSTALL_OP" && grep -q 'TREENB_D4_RESIGN_LIST_RESTORE' "$APP_DELEGATE" || { echo "FATAL[D4]: 校验失败" >&2; exit 18; }
  ok "D4: 重签本体后已安装列表恢复已注入"
else
  warn "D4: 未找到目标文件，跳过"
fi

# D5. #6 App ID 名额/到期/对应软件统计
APPID_LIST="$ROOT/upstream/openSSS/SideStore/Views/Settings/Advanced/DeveloperServices/AppIDs/AppIDsListView.swift"
if [ -f "$APPID_LIST" ]; then
python3 - "$APPID_LIST" <<'PYD5'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'TREENB_D5_APPID_QUOTA' in s:
    print('  D5 已注入'); sys.exit(0)
old = '''        List {
            Section(header: Text("Registered App IDs (\\(viewModel.appIDs.count))")) {'''
new = '''        // TREENB_D5_APPID_QUOTA: App ID 名额 / 到期 / 对应已安装软件统计
        let tnbLimit = UserDefaults.standard.activeAppsLimit ?? InstalledApp.freeAccountActiveAppsLimit
        let tnbInstalled = (try? DatabaseManager.shared.viewContext.fetch(InstalledApp.fetchRequest())) ?? []
        let tnbActive = tnbInstalled.filter { $0.isActive }
        let tnbNextExpiry = tnbActive.map(\\.expirationDate).min()
        let tnbDateFmt: DateFormatter = {
            let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; return f
        }()
        List {
            Section(header: Text("App ID 名额概览")) {
                HStack { Text("已注册 App ID"); Spacer(); Text("\\(viewModel.appIDs.count)").foregroundColor(.secondary) }
                HStack { Text("免费账号活跃名额"); Spacer(); Text("\\(tnbActive.count) / \\(tnbLimit)").foregroundColor(tnbActive.count >= tnbLimit ? .orange : .secondary) }
                HStack { Text("剩余可用名额"); Spacer(); Text("\\(max(tnbLimit - tnbActive.count, 0))").foregroundColor(.green) }
                if let next = tnbNextExpiry {
                    HStack { Text("最近签名到期"); Spacer(); Text(tnbDateFmt.string(from: next)).font(.caption).foregroundColor(.secondary) }
                }
                ForEach(tnbActive.sorted(by: { $0.expirationDate < $1.expirationDate }), id: \\.objectID) { app in
                    HStack {
                        Text(app.name.isEmpty ? app.bundleIdentifier : app.name).lineLimit(1)
                        Spacer()
                        Text(tnbDateFmt.string(from: app.expirationDate)).font(.caption2).foregroundColor(.secondary)
                    }
                }
            }
            Section(header: Text("Registered App IDs (\\(viewModel.appIDs.count))")) {'''
if old not in s:
    raise SystemExit('D5 锚点未命中，上游结构已变')
s = s.replace(old, new, 1)
open(p, 'w', encoding='utf-8').write(s)
print('  AppIDsListView.swift: 名额统计已注入（D5）')
PYD5
  grep -q 'TREENB_D5_APPID_QUOTA' "$APPID_LIST" || { echo "FATAL[D5]: 校验失败" >&2; exit 19; }
  ok "D5: App ID 名额查询已注入"
else
  warn "D5: 未找到 $APPID_LIST，跳过"
fi

# D6. #6 名额概览放到用户可见的「Apple ID」页（D5 注入的 SwiftUI AppIDsListView 无入口）
APPIDS_VC="$ROOT/upstream/openSSS/AltStore/Shell/AppleIDsViewController.swift"
if [ -f "$APPIDS_VC" ]; then
python3 - "$APPIDS_VC" <<'PYD6'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'TREENB_D6_APPID_QUOTA_VISIBLE' in s:
    print('  AppleIDsViewController.swift: D6 已注入'); sys.exit(0)
edits = [
('''    private enum Section: Int, CaseIterable
    {
        case teams
        case add
    }''',
 '''    private enum Section: Int, CaseIterable
    {
        case teams
        case add
        case quota // TREENB_D6_APPID_QUOTA_VISIBLE
    }'''),
('''        case .teams: return teams.isEmpty ? 1 : teams.count
        case .add: return 1
        case .none: return 0''',
 '''        case .teams: return teams.isEmpty ? 1 : teams.count
        case .add: return 1
        case .quota:
            let limit = UserDefaults.standard.activeAppsLimit ?? InstalledApp.freeAccountActiveAppsLimit
            let active = (try? DatabaseManager.shared.viewContext.fetch(InstalledApp.activeAppsFetchRequest())) ?? []
            let sorted = active.sorted { $0.expirationDate < $1.expirationDate }
            return 2 + sorted.count
        case .none: return 0'''),
('''        case .add:
            let cell = tableView.dequeueReusableCell(withIdentifier: SettingRowCell.reuseIdentifier, for: indexPath) as! SettingRowCell
            cell.configureCardBackground(position: .single)
            cell.configure(
                iconSystemName: "plus.circle", iconTint: ShellTheme.accentColor,
                title: NSLocalizedString("Add Apple ID", comment: ""))
            return cell

        case .none:''',
 '''        case .add:
            let cell = tableView.dequeueReusableCell(withIdentifier: SettingRowCell.reuseIdentifier, for: indexPath) as! SettingRowCell
            cell.configureCardBackground(position: .single)
            cell.configure(
                iconSystemName: "plus.circle", iconTint: ShellTheme.accentColor,
                title: NSLocalizedString("Add Apple ID", comment: ""))
            return cell

        case .quota: // TREENB_D6_APPID_QUOTA_VISIBLE
            let limit = UserDefaults.standard.activeAppsLimit ?? InstalledApp.freeAccountActiveAppsLimit
            let active = (try? DatabaseManager.shared.viewContext.fetch(InstalledApp.activeAppsFetchRequest())) ?? []
            let sorted = active.sorted { $0.expirationDate < $1.expirationDate }
            let fmt = DateFormatter()
            fmt.dateStyle = .medium
            fmt.timeStyle = .short
            let rows: [(String, String)] = {
                var r: [(String, String)] = [
                    ("App ID 活跃名额", "\\(active.count) / \\(limit)"),
                    ("剩余可用名额", "\\(max(limit - active.count, 0))")
                ]
                for app in sorted {
                    r.append((app.name.isEmpty ? app.bundleIdentifier : app.name,
                              fmt.string(from: app.expirationDate)))
                }
                return r
            }()
            let cell = tableView.dequeueReusableCell(withIdentifier: SettingRowCell.reuseIdentifier, for: indexPath) as! SettingRowCell
            let pos: ShellCardPosition = indexPath.row == 0 ? .top : (indexPath.row == rows.count - 1 ? .bottom : .middle)
            cell.configureCardBackground(position: pos)
            cell.configure(iconSystemName: "number", iconTint: ShellTheme.accentColor,
                           title: rows[indexPath.row].0, value: rows[indexPath.row].1)
            return cell

        case .none:'''),
('''        case .add:
            signIn()
        case .none:''',
 '''        case .add:
            signIn()
        case .quota:
            break
        case .none:'''),
]
for old, new in edits:
    if old not in s:
        raise SystemExit('D6 锚点未命中，上游结构已变')
    s = s.replace(old, new, 1)
open(p, 'w', encoding='utf-8').write(s)
print('  AppleIDsViewController.swift: 可见名额概览已注入（D6）')
PYD6
  grep -q 'TREENB_D6_APPID_QUOTA_VISIBLE' "$APPIDS_VC" || { echo "FATAL[D6]: 校验失败" >&2; exit 20; }
  ok "D6: Apple ID 页面可见名额概览已注入"
else
  warn "D6: 未找到 $APPIDS_VC，跳过"
fi

# D7. 软件源 storyboard 模块名对齐 TreeNB（上游写死 SideStore，instantiate 会崩）
SRC_STORYBOARD="$ROOT/upstream/openSSS/AltStore/Sources/Sources.storyboard"
if [ -f "$SRC_STORYBOARD" ]; then
python3 - "$SRC_STORYBOARD" <<'PYD7'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'TREENB_D7_SOURCES_MODULE' in s:
    print('  Sources.storyboard: D7 已注入'); sys.exit(0)
if 'customModule="SideStore"' not in s:
    raise SystemExit('D7 锚点未命中，上游结构已变')
s = s.replace('customModule="SideStore"', 'customModule="TreeNB"')
s = s.replace('<!-- TREENB_D7_SOURCES_MODULE -->', '')
s = s.replace('<document ', '<!-- TREENB_D7_SOURCES_MODULE -->\n<document ', 1)
open(p, 'w', encoding='utf-8').write(s)
print('  Sources.storyboard: customModule 已对齐 TreeNB（D7）')
PYD7
  grep -q 'TREENB_D7_SOURCES_MODULE' "$SRC_STORYBOARD" || { echo "FATAL[D7]: 校验失败" >&2; exit 21; }
  ok "D7: 软件源 storyboard 模块名已对齐"
else
  warn "D7: 未找到 $SRC_STORYBOARD，跳过"
fi

# D8. 已废弃：MinimuxerConstants.lockdowndPort 保持 let 62078
# 根因：ffi/src/provider.rs 的 c_addr_to_rust 只取 IP、丢弃端口，Swift 侧改端口无效。
# 传输层改由 D12（scripts/patch_idevice_ldprobe.py）在 Rust TcpProvider::connect 实现。

# D9. ldprobe 传输层自检入口：AppBootManager 启动链与安装链共用自检（不改端口/配置）
WRAPPER_FILE="$ROOT/upstream/openSSS/SideStore/Core/DeviceApi/MinimuxerWrapper.swift"
if [ -f "$WRAPPER_FILE" ]; then
python3 - "$WRAPPER_FILE" <<'PYD9'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'TREENB_D9_LDPROBE_BOOT' in s:
    print('  MinimuxerWrapper.swift: D9 已注入'); sys.exit(0)
old = '''func minimuxerStart(_ pairingFile: String, preferred: PairingProtocol? = nil) async throws {
    defer { debugLog("[openSSS] minimuxerStart(pairingFile) completed") }
    #if targetEnvironment(simulator)'''
new = '''func minimuxerStart(_ pairingFile: String, preferred: PairingProtocol? = nil) async throws {
    defer { debugLog("[openSSS] minimuxerStart(pairingFile) completed") }
    // TREENB_D9_LDPROBE_BOOT: 统一传输层自检入口（实际连接由 Rust TcpProvider 执行）
    #if !targetEnvironment(simulator)
    await TNBLockdownTransport.ensureStarted()
    #endif
    #if targetEnvironment(simulator)'''
if old not in s:
    raise SystemExit('D9 锚点未命中，上游结构已变')
s = s.replace(old, new, 1)
open(p, 'w', encoding='utf-8').write(s)
print('  MinimuxerWrapper.swift: minimuxerStart 已接入 ldprobe 自检（D9）')
PYD9
  grep -q 'TREENB_D9_LDPROBE_BOOT' "$WRAPPER_FILE" || { echo "FATAL[D9]: 校验失败" >&2; exit 23; }
  ok "D9: ldprobe 传输层自检入口已注入"
else
  warn "D9: 未找到 $WRAPPER_FILE，跳过"
fi

# D10. 每次操作前重试自检，并把自检结果附到 VPN 报错弹窗（免去抓系统日志）
if [ -f "$WRAPPER_FILE" ]; then
python3 - "$WRAPPER_FILE" <<'PYD10'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'TREENB_D10_LDPROBE_DIAG' in s:
    print('  MinimuxerWrapper.swift: D10 已注入'); sys.exit(0)
old1 = '    await AppBootManager.shared.waitForBootSequence()'
new1 = '''    await AppBootManager.shared.waitForBootSequence()
    // TREENB_D10_LDPROBE_DIAG: 每次签名/安装/续签前刷新自检（启动链失败可重试）
    #if !targetEnvironment(simulator)
    await TNBLockdownTransport.ensureStartedIfNeeded()
    #endif'''
old2 = '''            if case .failure(let error) = await isMinimuxerReady() {
                throw error.asOperationError
            }'''
new2 = '''            if case .failure(let error) = await isMinimuxerReady() {
                #if !targetEnvironment(simulator)
                let diag = TNBLockdownTransport.diagnosticSummary
                switch error {
                case .noVPN(let r): throw OperationError.noVPN(reason: r + "\\n【ldprobe 传输层】" + diag)
                case .invalidVPN(let r): throw OperationError.invalidVPN(reason: r + "\\n【ldprobe 传输层】" + diag)
                default: break
                }
                #endif
                throw error.asOperationError
            }'''
if old1 not in s or old2 not in s:
    raise SystemExit('D10 锚点未命中，上游结构已变')
s = s.replace(old1, new1, 1).replace(old2, new2, 1)
open(p, 'w', encoding='utf-8').write(s)
print('  MinimuxerWrapper.swift: 操作前自检 + 报错附诊断已注入（D10）')
PYD10
  grep -q 'TREENB_D10_LDPROBE_DIAG' "$WRAPPER_FILE" || { echo "FATAL[D10]: 校验失败" >&2; exit 24; }
  ok "D10: ldprobe 诊断直出报错弹窗 + 操作前重试已注入"
else
  warn "D10: 未找到 $WRAPPER_FILE，跳过"
fi

# D13. 导入配对文件后同步首选协议，避免首选指向未配置的另一协议导致 pairingNotLoaded
PFM_FILE="$ROOT/upstream/openSSS/SideStore/Core/Pairing/PairingFileManager.swift"
if [ -f "$PFM_FILE" ]; then
python3 - "$PFM_FILE" <<'PYD13'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'TREENB_D13_PAIRING_PROTOCOL' in s:
    print('  PairingFileManager.swift: D13 已注入'); sys.exit(0)
old = '''        debugLog("[PairingFile] Saved \\(parsed.mode.rawValue) pairing file to: \\(destinationURL.path)")
        UserDefaults.standard.isPairingReset = false
        return parsed'''
new = '''        debugLog("[PairingFile] Saved \\(parsed.mode.rawValue) pairing file to: \\(destinationURL.path)")
        UserDefaults.standard.isPairingReset = false
        // TREENB_D13_PAIRING_PROTOCOL: 导入哪份配对文件就以哪份为首选/当前协议，
        // 避免首选协议仍指向未配置的另一协议，导致 minimuxer 以错协议启动而 pairingNotLoaded
        self.preferredProtocol = parsed.mode
        self.persistedActiveProtocol = parsed.mode
        return parsed'''
if old not in s:
    raise SystemExit('D13 锚点未命中，上游结构已变')
s = s.replace(old, new, 1)
open(p, 'w', encoding='utf-8').write(s)
print('  PairingFileManager.swift: 导入后同步首选协议已注入（D13）')
PYD13
  grep -q 'TREENB_D13_PAIRING_PROTOCOL' "$PFM_FILE" || { echo "FATAL[D13]: 校验失败" >&2; exit 25; }
  ok "D13: 导入配对文件后同步首选协议已注入"
else
  warn "D13: 未找到 $PFM_FILE，跳过"
fi

log "✅ 全部补丁执行完毕。下一步：xcodegen generate && 真机 Spike（docs/启动链改造设计.md §5）"
