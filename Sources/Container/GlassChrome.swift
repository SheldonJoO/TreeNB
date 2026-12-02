//
//  GlassChrome.swift
//  TreeNB
//
//  全 App 毛玻璃（导航栏 + Tab 栏）——v4：手动插视图 + 修穿模
//
//  真机证据链（2026-12-02）：
//   - v3「交给系统原生 Liquid Glass」：绑死 iOS26 SDK，旧链(Xcode16.4/iOS18.5)
//     编出的包在 iOS27 上被当老 App，系统不放行 → 玻璃全没。
//   - v2「系统 UIBarAppearance.backgroundEffect」：回退后真机仍无玻璃（用户确认）。
//     原因：iOS27 对旧 SDK 包，系统压根不渲染 bar 的 backgroundEffect。
//   - v1「手动插 UIVisualEffectView」是唯一真机见过玻璃的实现，但穿模：blur
//     约束贴满整个 bar（含大标题区）+ 系统 layout 把它顶到标题之上。
//  v4 保留 v1 的手动 blur（不依赖系统渲染，旧链也能出），并修穿模：
//   ① blur 高度锁到「背景区」，不覆盖大标题区；
//   ② 每次 layout 后 sendSubviewToBack，锁在标题/按钮之下；
//   ③ blur 不改系统 appearance，只清掉 bar 的原生不透明背景图。
//

import UIKit
import ObjectiveC

private let tnbGlassBlurTag = 20261125

// 防重入门禁：attach() 内部的 setBackgroundImage / 约束激活 / sendSubviewToBack
// 都会再次触发 bar 的 layoutSubviews；swizzler 因此会重进 attach，无限递归→主线程
// 死锁→卡在启动页。此标志保证 attach 执行期间的重入直接返回，切断递归。
private var tnbGlassAttaching = false

private enum GlassChromeOnce {
    static let run: Void = {
        GlassChrome.swizzle(UINavigationBar.self, newSelectorName: "tnbGlassNavLayout")
        GlassChrome.swizzle(UITabBar.self, newSelectorName: "tnbGlassTabLayout")
    }()
}

enum GlassChrome {
    /// 在 UIApplicationMain 之前调用一次。手动给每个 bar 挂毛玻璃视图，
    /// 不依赖 iOS26 SDK 的系统渲染，旧链编出的包在 iOS27 上也有玻璃。
    static func install() {
        _ = GlassChromeOnce.run
        // 字面量进二进制，供 assemble_ipa.sh 校验 v4 手动玻璃已编入。
        NSLog("[TreeNB] TNB_GLASS_APPEARANCE_V2 installed (v4 manual blur)")
    }

    /// 保留 appearance 工厂给 ShellTabBar 用——改成透明背景，让手动 blur 透出来；
    /// 不再设 backgroundEffect（iOS27 对旧 SDK 包不渲染它）。
    static func makeNavigationAppearance() -> UINavigationBarAppearance {
        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        appearance.backgroundColor = .clear
        appearance.shadowColor = .clear
        return appearance
    }

    static func makeTabBarAppearance() -> UITabBarAppearance {
        let appearance = UITabBarAppearance()
        appearance.configureWithTransparentBackground()
        appearance.backgroundColor = .clear
        appearance.shadowColor = .clear
        return appearance
    }

    fileprivate static func swizzle(_ cls: AnyClass, newSelectorName: String) {
        let originalSelector = NSSelectorFromString("layoutSubviews")
        let newSelector = NSSelectorFromString(newSelectorName)
        guard let originalMethod = class_getInstanceMethod(cls, originalSelector),
              let newMethod = class_getInstanceMethod(cls, newSelector) else { return }

        if class_addMethod(cls, originalSelector,
                           method_getImplementation(newMethod),
                           method_getTypeEncoding(newMethod)) {
            class_replaceMethod(cls, newSelector,
                                method_getImplementation(originalMethod),
                                method_getTypeEncoding(originalMethod))
        } else {
            method_exchangeImplementations(originalMethod, newMethod)
        }
    }

    fileprivate static func attach(to bar: UIView) {
        // 防重入门禁：attach 内 setBackgroundImage / 约束激活 / sendSubviewToBack
        // 都会再次触发 layoutSubviews；swizzler 重进 attach，无门禁则无限递归→
        // 主线程死锁→卡在启动页。执行期间的重入直接返回，切断递归。
        guard !tnbGlassAttaching else { return }
        tnbGlassAttaching = true
        defer { tnbGlassAttaching = false }

        let blur: UIVisualEffectView
        let isNew: Bool
        if let existing = bar.viewWithTag(tnbGlassBlurTag) as? UIVisualEffectView {
            blur = existing
            isNew = false
        } else {
            isNew = true
            blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
            blur.tag = tnbGlassBlurTag
            blur.isUserInteractionEnabled = false
            blur.clipsToBounds = true

            if #available(iOS 13.0, *) {
                blur.layer.cornerRadius = bar is UINavigationBar ? 20 : 22
                blur.layer.maskedCorners = bar is UINavigationBar
                    ? [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
                    : [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            }
            blur.layer.borderWidth = 0.5
            blur.layer.borderColor = UIColor.separator.withAlphaComponent(0.35).cgColor

            // 轻微色调层：深浅模式都看得出玻璃质感。
            let tint = UIView()
            tint.isUserInteractionEnabled = false
            tint.translatesAutoresizingMaskIntoConstraints = false
            tint.backgroundColor = UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor(red: 0, green: 0, blue: 0, alpha: 0.22)
                    : UIColor(red: 1, green: 1, blue: 1, alpha: 0.38)
            }
            blur.contentView.addSubview(tint)
            NSLayoutConstraint.activate([
                tint.leadingAnchor.constraint(equalTo: blur.contentView.leadingAnchor),
                tint.trailingAnchor.constraint(equalTo: blur.contentView.trailingAnchor),
                tint.topAnchor.constraint(equalTo: blur.contentView.topAnchor),
                tint.bottomAnchor.constraint(equalTo: blur.contentView.bottomAnchor),
            ])

            bar.insertSubview(blur, at: 0)
            blur.translatesAutoresizingMaskIntoConstraints = false
            // 关键①：高度锁到背景区，不贴满大标题区（修穿模）。
            let bgHeight = bar is UINavigationBar ? 44 : 49
            NSLayoutConstraint.activate([
                blur.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
                blur.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
                blur.topAnchor.constraint(equalTo: bar.topAnchor),
                blur.heightAnchor.constraint(equalToConstant: CGFloat(bgHeight)),
            ])

            // 清掉系统原生不透明背景，否则它盖在 blur 上面。
            // 只在首次创建时做一次：setBackgroundImage / backgroundImage 会触发
            // bar 重新 layout，若每次 layout 都做就是死循环的源头。
            if let navigationBar = bar as? UINavigationBar {
                navigationBar.isTranslucent = true
                navigationBar.setBackgroundImage(UIImage(), for: .default)
                navigationBar.shadowImage = UIImage()
            } else if let tabBar = bar as? UITabBar {
                tabBar.isTranslucent = true
                tabBar.backgroundImage = UIImage()
                tabBar.shadowImage = UIImage()
            }
        }

        // 关键②：仅当 blur 不在最底层时才压回去（sendSubviewToBack 本身也会
        // 触发 layout，无条件每次调用同样是死循环源头）。已在底层则跳过。
        if bar.subviews.first !== blur {
            bar.sendSubviewToBack(blur)
        }
    }
}

extension UINavigationBar {
    @objc(tnbGlassNavLayout)
    fileprivate func tnbGlassNavLayout() {
        // 交换后这里实际调用的是系统原 layoutSubviews。
        tnbGlassNavLayout()
        GlassChrome.attach(to: self)
    }
}

extension UITabBar {
    @objc(tnbGlassTabLayout)
    fileprivate func tnbGlassTabLayout() {
        tnbGlassTabLayout()
        GlassChrome.attach(to: self)
    }
}
