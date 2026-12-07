import Foundation

/// 把 tap/权限检查放到后台队列，同时用主线程心跳发现主线程卡死。
///
/// 只要幕帘还在，主线程卡死就意味着用户看不见屏幕、也无法通过菜单撤幕。
/// 这时后台看门狗会主动结束进程，让 WindowServer 销毁幕帘窗口，恢复物理输入；
/// LaunchAgent 如果已安装，会在进程退出后重新拉起。
public final class HealthWatchdog {
    public var interval: TimeInterval = 0.5
    public var mainThreadTimeout: TimeInterval = 8.0
    /// 失效持续期间重复上报的间隔；幕帘不会因为失效被撤下，重试需要持续进行。
    public var repeatInterval: TimeInterval = 5.0
    public var check: (() -> String?)?
    public var onFailure: ((String) -> Void)?
    public var onHealthy: (() -> Void)?
    public var onMainThreadStalled: (() -> Void)?

    private let queue = DispatchQueue(label: "io.github.notochen.auleum.health-watchdog", qos: .utility)
    private let lock = NSLock()
    private var source: DispatchSourceTimer?
    private var mainTimer: Timer?
    private var lastHeartbeat: TimeInterval = 0
    private var lastTickAt: TimeInterval = 0
    private var lastFailureReportedAt: TimeInterval?
    private var stallReported = false
    private var running = false
    private var generation: UInt64 = 0

    public init() {}

    deinit {
        stop()
    }

    /// 单调时钟：NTP 校时或用户改系统时间不会让看门狗误判卡死。
    /// `systemUptime` 在睡眠期间不前进，也顺带避免把睡眠当成主线程停摆。
    private static func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    public func start() {
        stop()
        let now = Self.now()
        lock.lock()
        generation &+= 1
        let startedGeneration = generation
        running = true
        lastHeartbeat = now
        lastTickAt = now
        lastFailureReportedAt = nil
        stallReported = false
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let timer = Timer(timeInterval: self.interval, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                self.lastHeartbeat = Self.now()
                self.lock.unlock()
            }
            timer.tolerance = min(0.25, self.interval * 0.25)

            // 在同一把锁下校验 generation 并替换 mainTimer，彻底杜绝 stop() 竞态泄漏心跳 Timer。
            self.lock.lock()
            let stillCurrent = self.running && self.generation == startedGeneration
            let previous = self.mainTimer
            if stillCurrent {
                self.mainTimer = timer
            }
            self.lock.unlock()

            previous?.invalidate()
            if stillCurrent {
                RunLoop.main.add(timer, forMode: .common)
            } else {
                timer.invalidate()
            }
        }

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in self?.tick(generation: startedGeneration) }
        lock.lock()
        let stillCurrent = running && generation == startedGeneration
        if stillCurrent {
            source = timer
        }
        lock.unlock()
        if stillCurrent {
            timer.resume()
        } else {
            timer.cancel()
        }
    }

    public func stop() {
        lock.lock()
        running = false
        generation &+= 1
        let currentSource = source
        source = nil
        let currentMainTimer = mainTimer
        mainTimer = nil
        lock.unlock()

        currentSource?.setEventHandler {}
        currentSource?.cancel()

        // 提前摘出 mainTimer 局部引用，确保在后台线程 deinit 时仍能安全回主线程销毁，绝不泄漏。
        if let currentMainTimer {
            if Thread.isMainThread {
                currentMainTimer.invalidate()
            } else {
                DispatchQueue.main.async {
                    currentMainTimer.invalidate()
                }
            }
        }
    }

    private func isRunning(generation: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return running && self.generation == generation
    }

    private func tick(generation tickGeneration: UInt64) {
        let now = Self.now()
        lock.lock()
        guard running, generation == tickGeneration else {
            lock.unlock()
            return
        }
        // 后台队列自己都停摆超过主线程阈值，说明整机睡过一觉；
        // 重置心跳，不要把睡眠误判成主线程卡死。主线程卡死时后台队列仍会按时 tick。
        let suspended = now - lastTickAt > mainThreadTimeout
        lastTickAt = now
        if suspended {
            lastHeartbeat = now
            stallReported = false
            lock.unlock()
            return
        }
        let heartbeat = lastHeartbeat
        let stalled = now - heartbeat > mainThreadTimeout
        if !stalled {
            stallReported = false
        }
        lock.unlock()

        if stalled {
            lock.lock()
            let shouldReport = running && generation == tickGeneration && !stallReported
            if shouldReport { stallReported = true }
            lock.unlock()
            if shouldReport {
                onMainThreadStalled?()
            }
            return
        }

        guard let failure = check?() else {
            lock.lock()
            let wasFailing = running && generation == tickGeneration && lastFailureReportedAt != nil
            if running && generation == tickGeneration {
                lastFailureReportedAt = nil
                stallReported = false
            }
            lock.unlock()
            if wasFailing {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isRunning(generation: tickGeneration) else { return }
                    self.onHealthy?()
                }
            }
            return
        }

        lock.lock()
        guard running, generation == tickGeneration else {
            lock.unlock()
            return
        }
        let shouldReport = lastFailureReportedAt.map {
            now - $0 >= repeatInterval
        } ?? true
        if shouldReport {
            lastFailureReportedAt = now
        }
        lock.unlock()
        if shouldReport {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isRunning(generation: tickGeneration) else { return }
                self.onFailure?(failure)
            }
        }
    }
}
