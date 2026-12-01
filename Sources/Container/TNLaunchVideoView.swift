//
//  TNLaunchVideoView.swift
//  TreeNB —— 开屏 logo 视频
//
//  用户诉求：开屏不要全屏视频，要系统 LaunchScreen 那种白底 + 88pt logo 的版式，
//  只是把静态 AppLogo 换成"网站头像同款"的动画视频（logo 大小、无声音）。
//
//  系统 LaunchScreen.storyboard 是静态的，不能播视频。做法：在 App 内冷启动
//  覆盖一层与 LaunchScreen 完全一致视觉的 UIView（systemBackground 白/黑底 +
//  88pt 正方形视频 + 🌲树应用 + 正在启动...），系统启动页消失的瞬间接管，
//  看起来就是"启动页 logo 动起来了"。视频播完 / 点击 / 5 秒兜底自动移除。
//  视频资源由 patch_upstream.sh A0.2 从 config/LaunchVideo/launch.mp4 注入 bundle，
//  缺失时静默降级为静态 AppLogo，不影响启动。
//

import UIKit
import AVFoundation

final class TNLaunchVideoView: UIView {

    private var player: AVPlayer?
    private var playerLayer: AVPlayerLayer?
    private var endObserver: NSObjectProtocol?
    private var didDismiss = false

    /// 注入到 keyWindow 上。幂等：已有覆盖层时不重复添加。
    static func installIfNeeded(in view: UIView) {
        guard let window = view.window ?? UIApplication.shared.keyWindow,
              !window.subviews.contains(where: { $0 is TNLaunchVideoView }) else { return }
        let overlay = TNLaunchVideoView(frame: window.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.addSubview(overlay)
        overlay.start()
    }

    private func start() {
        backgroundColor = .systemBackground

        let stack = UIStackView(arrangedSubviews: [logoBox(), brandLabel(), statusLabel()])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        let tap = UITapGestureRecognizer(target: self, action: #selector(dismissIntro))
        addGestureRecognizer(tap)

        // 5 秒兜底：即使视频加载失败也不能卡住启动。
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.dismissIntro()
        }
    }

    private func logoBox() -> UIView {
        let box = UIView()
        box.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: 88),
            box.heightAnchor.constraint(equalToConstant: 88),
        ])

        guard let url = Bundle.main.url(forResource: "launch", withExtension: "mp4") else {
            box.addSubview(fallbackLogo())
            return box
        }

        let player = AVPlayer(url: url)
        player.isMuted = true                // 无声音
        player.preventsDisplaySleepDuringVideoPlayback = false
        self.player = player

        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect   // logo 完整显示，不裁切
        layer.frame = CGRect(x: 0, y: 0, width: 88, height: 88)
        box.layer.addSublayer(layer)
        self.playerLayer = layer
        box.layoutIfNeeded()

        // 播完自动移除
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem,
            queue: .main
        ) { [weak self] _ in
            self?.dismissIntro()
        }
        player.play()
        return box
    }

    private func fallbackLogo() -> UIImageView {
        let iv = UIImageView(image: UIImage(named: "AppLogo"))
        iv.contentMode = .scaleAspectFit
        iv.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iv.widthAnchor.constraint(equalToConstant: 88),
            iv.heightAnchor.constraint(equalToConstant: 88),
        ])
        return iv
    }

    private func brandLabel() -> UILabel {
        let l = UILabel()
        l.text = "🌲树应用"
        l.font = .systemFont(ofSize: 17, weight: .regular)
        l.textColor = .label
        l.textAlignment = .center
        return l
    }

    private func statusLabel() -> UILabel {
        let l = UILabel()
        l.text = "正在启动..."
        l.font = .systemFont(ofSize: 13)
        l.textColor = .secondaryLabel
        l.textAlignment = .center
        return l
    }

    @objc private func dismissIntro() {
        guard !didDismiss else { return }
        didDismiss = true
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        player?.pause()
        player = nil
        UIView.animate(withDuration: 0.25, animations: { self.alpha = 0 }) { _ in
            self.removeFromSuperview()
        }
    }

    deinit {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }
}
