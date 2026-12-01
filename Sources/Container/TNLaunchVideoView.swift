//
//  TNLaunchVideoView.swift
//  TreeNB —— 冷启动视频启动页
//
//  设计（用户要求：启动页 logo 换成视频）：
//   · App 冷启动时全屏播放一次电路树动画视频（480×480 正方形，电路树 + "OS" 字样）。
//   · 视频按 aspectFit 居中，不拉伸变形；四周背景用视频首帧抽色 #22293D 铺满，
//     保证背景与视频一致、不露白边。
//   · 播完自动淡出；点击可提前跳过。播过一次后本次进程内不再出现（标记在 UserDefaults，
//     但每次冷启动进程都会重新播，符合"启动页"语义）。
//   · 资源缺失或播放失败时静默降级——绝不影响 App 正常启动（本项目启动链脆弱，
//     历史上任何启动期异常都可能导致黑屏/闪退，必须零副作用）。
//

import UIKit
import AVFoundation

final class TNLaunchVideoView: UIView {

    // 视频首帧抽色（RGB 34,41,61）——背景与视频同源，避免播时露边。
    private static let videoBg = UIColor(red: 34.0 / 255.0, green: 41.0 / 255.0, blue: 61.0 / 255.0, alpha: 1.0)

    private var player: AVPlayer?
    private var playerLayer: AVPlayerLayer?
    private var endObserver: NSObjectProtocol?
    private var skipButton: UIButton?

    /// 冷启动视频只播一次（进程级）。深链接管 guest 时不调用这里，互不干扰。
    private static var hasShownThisProcess = false

    /// 挂载到根视图（ShellTabBarController.view）。非 App 启动路径调用会安全跳过。
    static func installIfNeeded(in rootView: UIView) {
        guard !hasShownThisProcess else { return }
        hasShownThisProcess = true

        guard let url = Bundle.main.url(forResource: "launch", withExtension: "mp4"),
              FileManager.default.fileExists(atPath: url.path) else {
            NSLog("[TreeNB] launch video resource missing; skip intro")
            return
        }

        let overlay = TNLaunchVideoView(frame: rootView.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.backgroundColor = videoBg
        overlay.isUserInteractionEnabled = true
        rootView.addSubview(overlay)

        // 全屏点击跳过（在实例方法内用 self 作 target，避免跨实例 #selector 解析问题）
        overlay.setupTapToSkip()

        let player = AVPlayer(url: url)
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect   // 480×480 正方形居中，不拉伸
        layer.frame = rootView.bounds
        layer.backgroundColor = videoBg.cgColor
        overlay.layer.addSublayer(layer)
        overlay.player = player
        overlay.playerLayer = layer

        // 右下角「跳过」提示（不抢点击，仅视觉提示）
        let skip = UIButton(type: .system)
        skip.setTitle("跳过", for: .normal)
        skip.setTitleColor(.white.withAlphaComponent(0.75), for: .normal)
        skip.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        skip.backgroundColor = UIColor.black.withAlphaComponent(0.28)
        skip.layer.cornerRadius = 14
        skip.translatesAutoresizingMaskIntoConstraints = false
        skip.isUserInteractionEnabled = false  // 点击由 overlay 的 tap 统一处理
        overlay.addSubview(skip)
        overlay.skipButton = skip
        NSLayoutConstraint.activate([
            skip.trailingAnchor.constraint(equalTo: overlay.trailingAnchor, constant: -20),
            skip.bottomAnchor.constraint(equalTo: overlay.bottomAnchor, constant: -34),
            skip.widthAnchor.constraint(equalToConstant: 60),
            skip.heightAnchor.constraint(equalToConstant: 28)
        ])

        overlay.endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { [weak overlay] _ in
            overlay?.dismissIntro()
        }

        // 兜底：视频异常/卡顿时 6 秒后强制移除，绝不让启动页卡住。
        DispatchQueue.main.asyncAfter(deadline: .now() + 6.0) { [weak overlay] in
            overlay?.dismissIntro()
        }

        player.play()
    }

    /// 在实例内部注册手势，target 用 self。#selector(self.dismiss) 在类上下文里能正确解析到 @objc 方法。
    fileprivate func setupTapToSkip() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(TNLaunchVideoView.dismissIntro))
        addGestureRecognizer(tap)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer?.frame = bounds
    }

    @objc fileprivate func dismissIntro() {
        guard superview != nil else { return }
        if let observer = endObserver {
            NotificationCenter.default.removeObserver(observer)
            endObserver = nil
        }
        UIView.animate(withDuration: 0.3, animations: {
            self.alpha = 0
        }) { [weak self] _ in
            self?.player?.pause()
            self?.player = nil
            self?.playerLayer?.removeFromSuperlayer()
            self?.playerLayer = nil
            self?.removeFromSuperview()
        }
    }

    deinit {
        if let observer = endObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}
