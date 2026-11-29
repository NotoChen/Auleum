import AppKit
import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// 展示模式视频背景的可用性检查。展示窗口负责渲染，这里只做轻量的
/// 文件/类型判断；真正的播放失败由 `PresentationVideoBackgroundView` 兜底。
public enum PresentationVideoLoader {
    public static let allowedContentTypes: [UTType] = [
        .movie, .mpeg4Movie, .quickTimeMovie, .video,
    ]

    public static func isLoadable(path: String) -> Bool {
        guard !path.isEmpty else { return false }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.isReadableFile(atPath: path) else {
            return false
        }
        guard let type = UTType(filenameExtension: url.pathExtension) else {
            return false
        }
        return type.conforms(to: .movie) || type.conforms(to: .video)
    }

    /// 选择文件后异步确认容器可播放且至少有一条视频轨。
    /// 只用于设置页提示，不在事件 tap 或起幕路径上阻塞。
    public static func isPlayable(path: String) async -> Bool {
        guard isLoadable(path: path) else { return false }
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        guard (try? await asset.load(.isPlayable)) == true else {
            return false
        }
        let tracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        return !tracks.isEmpty
    }
}

/// 循环、静音的视频背景。每个展示窗口一份播放器，避免依赖
/// 单个 AVPlayer 同时驱动多个 AVPlayerLayer 的未保证行为。
final class PresentationVideoBackgroundView: NSView {
    var onUnavailable: (() -> Void)?
    /// 首帧已经可以显示。画布在此之前继续显示图片或默认背景，
    /// 避免视频解码的约 0.3 秒里只剩一块黑屏。
    var onReadyForDisplay: (() -> Void)?

    private var playerLayer: AVPlayerLayer?
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var currentItemObservation: NSKeyValueObservation?
    private var statusObservation: NSKeyValueObservation?
    private var readinessObservation: NSKeyValueObservation?
    private(set) var isReadyForDisplay = false
    private(set) var videoPath: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 没有视频时不要创建 AVPlayerLayer：它会建立 FigVideoReceiver 和整屏
    /// surface，白白增加起幕成本。只有真正配置视频时才挂上去。
    private func ensurePlayerLayer() -> AVPlayerLayer {
        if let playerLayer {
            attachPlayerLayerIfNeeded(playerLayer)
            return playerLayer
        }
        let layer = AVPlayerLayer()
        layer.videoGravity = .resizeAspectFill
        layer.frame = bounds
        layer.contentsScale = window?.backingScaleFactor ?? 1
        playerLayer = layer
        readinessObservation = layer.observe(
            \.isReadyForDisplay,
            options: [.new]
        ) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            DispatchQueue.main.async {
                guard let self,
                      self.playerLayer === layer,
                      !self.isReadyForDisplay else { return }
                self.isReadyForDisplay = true
                self.onReadyForDisplay?()
            }
        }
        attachPlayerLayerIfNeeded(layer)
        return layer
    }

    private func attachPlayerLayerIfNeeded(_ playerLayer: AVPlayerLayer) {
        guard playerLayer.superlayer == nil, let host = layer else { return }
        host.addSublayer(playerLayer)
        playerLayer.frame = bounds
    }

    override func layout() {
        super.layout()
        playerLayer?.frame = bounds
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let playerLayer {
            attachPlayerLayerIfNeeded(playerLayer)
            playerLayer.contentsScale = window?.backingScaleFactor ?? 1
        }
    }

    /// 返回 false 表示没有可播放路径。播放失败会异步回调 `onUnavailable`，
    /// 让画布回落到图片或默认背景，而不是留下一块黑屏。
    @discardableResult
    func setVideo(path: String?) -> Bool {
        clear()
        guard let path, !path.isEmpty else { return false }
        let item = AVPlayerItem(url: URL(fileURLWithPath: path))
        let player = AVQueuePlayer()
        // 幕帘视频只做视觉背景，任何音轨都静音，避免突然出声。
        player.isMuted = true
        player.actionAtItemEnd = .none
        player.automaticallyWaitsToMinimizeStalling = false
        let looper = AVPlayerLooper(player: player, templateItem: item)
        ensurePlayerLayer().player = player
        self.player = player
        self.looper = looper
        videoPath = path
        observePlaybackFailures(of: player, path: path)
        // 文件损坏或被删除时，AVPlayerLooper 不会产生 currentItem，只把
        // 错误放在 looper.error 里；延迟检查一次，让画布真正回落到兜底。
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self,
                  self.videoPath == path,
                  self.player?.currentItem == nil,
                  self.looper?.error != nil else { return }
            self.onUnavailable?()
        }
        player.play()
        return true
    }

    /// AVPlayerLooper 会复制模板 item 来循环，模板自身的 status 捕获不到
    /// 实际播放失败；改为观察队列当前真正在播的 item，循环换 item 时重挂。
    private func observePlaybackFailures(of player: AVQueuePlayer, path: String) {
        currentItemObservation = player.observe(
            \.currentItem,
            options: [.initial, .new]
        ) { [weak self] player, _ in
            DispatchQueue.main.async {
                guard let self, self.videoPath == path else { return }
                self.observeStatus(of: player.currentItem, path: path)
            }
        }
    }

    private func observeStatus(of item: AVPlayerItem?, path: String) {
        statusObservation = item?.observe(\.status, options: [.initial, .new]) {
            [weak self] item, _ in
            guard item.status == .failed else { return }
            DispatchQueue.main.async {
                guard let self, self.videoPath == path else { return }
                self.onUnavailable?()
            }
        }
    }

    func setPlayback(active: Bool) {
        guard let player else { return }
        if active {
            player.play()
        } else {
            player.pause()
        }
    }

    func clear() {
        currentItemObservation = nil
        statusObservation = nil
        readinessObservation = nil
        isReadyForDisplay = false
        playerLayer?.player = nil
        playerLayer?.removeFromSuperlayer()
        playerLayer = nil
        player?.pause()
        player = nil
        looper = nil
        videoPath = nil
    }

    deinit {
        clear()
    }
}
