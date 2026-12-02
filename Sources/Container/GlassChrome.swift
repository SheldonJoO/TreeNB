//
//  GlassChrome.swift
//  TreeNB
//
//  全 App 毛玻璃（导航栏 + Tab 栏）——v2（2026-12-02 从 v3 回退）
//
//  v1 用 method swizzling 往 UINavigationBar / UITabBar 里 insertSubview
//  挂自定义 UIVisualEffectView。真机出现「穿模」：自定义 blur 的 frame 跟随
//  bar 的 layoutSubviews 变化，覆盖到大标题区域且层级压住标题/内容。
//
//  v2 不再碰 bar 的子视图层级，直接用系统 UIBarAppearance.backgroundEffect：
//  UINavigationBar / UITabBar 自己按这个 effect 生成并管理背景 UIVisualEffectView，
//  标题、按钮、内容都在正确层级之上，不会穿模；iOS 13~27 都有真实动态毛玻璃。
//  不依赖 iOS 26 SDK 的 .glassEffect()，旧链(Xcode16.4/iOS18.5)即可编出玻璃。
//
//  v3（11-27，已撤销）曾改为「iOS26+ 不设 backgroundEffect、交给系统渲染原生
//  Liquid Glass」，结果把玻璃绑死在 iOS26 SDK：旧链编出的包在 iOS27 上被当老 App，
//  系统不放行，玻璃全没；而换 SDK 又会连带翻掉 Rust/签名链。
//  2026-12-02 回退 v2，让玻璃与签名彻底解耦：旧链出毛玻璃，签名链不动。
//

import UIKit

enum GlassChrome {
    /// 在 UIApplicationMain 之前调用一次。只设置 UIAppearance 代理，
    /// 不 swizzle、不插子视图，所有 bar（含模态弹出的导航控制器）统一生效。
    static func install() {
        let nav = makeNavigationAppearance()
        UINavigationBar.appearance().standardAppearance = nav
        UINavigationBar.appearance().compactAppearance = nav
        UINavigationBar.appearance().scrollEdgeAppearance = nav

        let tab = makeTabBarAppearance()
        UITabBar.appearance().standardAppearance = tab
        if #available(iOS 15.0, *) {
            UITabBar.appearance().scrollEdgeAppearance = tab
        }

        // 字面量进二进制，供 assemble_ipa.sh 校验 v2 已编入。
        NSLog("[TreeNB] TNB_GLASS_APPEARANCE_V2 installed")
    }

    /// ShellTabBarController.makeNavigationBarAppearance() 也用这份appearance，
    /// 避免它自己创建的 opaque appearance 覆盖全局设置。
    static func makeNavigationAppearance() -> UINavigationBarAppearance {
        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        appearance.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterial)
        appearance.backgroundColor = .clear
        appearance.shadowColor = .clear
        return appearance
    }

    static func makeTabBarAppearance() -> UITabBarAppearance {
        let appearance = UITabBarAppearance()
        appearance.configureWithTransparentBackground()
        appearance.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterial)
        appearance.backgroundColor = .clear
        appearance.shadowColor = .clear
        return appearance
    }
}
