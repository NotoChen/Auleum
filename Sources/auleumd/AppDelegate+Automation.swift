import AppKit
import AuleumKit

extension AppDelegate {
    // MARK: - 自动化

    func startAutomationScheduler() {
        guard config.idleAutoVeilEnabled || config.scheduleEnabled else {
            stopAutomationScheduler()
            return
        }
        guard automationTimer == nil else { return }
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            self?.tickAutomation()
        }
        timer.tolerance = 1.0
        RunLoop.main.add(timer, forMode: .common)
        automationTimer = timer
        tickAutomation()
    }

    func stopAutomationScheduler() {
        automationTimer?.invalidate()
        automationTimer = nil
    }

    func tickAutomation(now: Date = Date()) {
        let idleSeconds = InputIdleMonitor.secondsSinceLastInput(
            includeSynthetic: effectiveRemoteMode
        )
        if idleSeconds < 5 {
            idleTriggerArmed = true
        }

        if !config.scheduleEnabled {
            scheduleWasInside = false
        }
        let scheduleInside = AuleumAutomationPolicy.scheduleContains(
            enabled: config.scheduleEnabled,
            weekdays: config.scheduleWeekdays,
            startMinutes: config.scheduleStartMinutes,
            endMinutes: config.scheduleEndMinutes,
            date: now
        )
        if scheduleInside {
            if !scheduleWasInside {
                if state.isOn {
                    // 时间窗开始时幕帘已经开着（手动/场景/正在验证），
                    // 本次窗口视为已处理，避免撤幕后又被立刻重新起幕。
                    scheduleWasInside = true
                } else if state == .idle,
                          controlServerReady,
                          NSApp.modalWindow == nil,
                          now >= automationRetryAfter {
                    // 只有真正起幕成功才标记已进入窗口；失败时保持未进入，
                    // automationRetryAfter 到期后继续重试。
                    scheduleWasInside = startAutomationVeil(trigger: .schedule)
                }
            }
        } else if scheduleWasInside {
            // 锁屏/睡眠/认证期间不消耗自动退幕窗口，等回到活跃幕帘态再处理。
            if config.scheduleAutoExit,
               veilOn,
               sessionTrigger == .schedule {
                guard state == .active, !sessionInactive, !systemAsleep else { return }
                scheduleWasInside = false
                audit.write("schedule_window_ended", [:])
                requestExit(trigger: .schedule)
            } else {
                scheduleWasInside = false
            }
        }

        guard state == .idle,
              controlServerReady,
              NSApp.modalWindow == nil,
              AuleumAutomationPolicy.shouldStartForIdle(
                enabled: config.idleAutoVeilEnabled,
                idleSeconds: idleSeconds,
                threshold: config.idleAutoVeilSeconds
              ) else {
            return
        }
        guard idleTriggerArmed else { return }
        guard now >= automationRetryAfter else { return }
        if startAutomationVeil(trigger: .idle) {
            idleTriggerArmed = false
        }
    }

    @discardableResult
    func startAutomationVeil(trigger: AuleumTrigger) -> Bool {
        guard state == .idle else { return false }
        let response = turnOn(
            trigger: trigger,
            protectionMinutes: trigger == .schedule
                ? 0
                : config.defaultProtectionMinutes
        )
        if !response.ok {
            audit.write("automation_start_failed", [
                "trigger": trigger.rawValue,
                "reason": response.message,
            ])
            NSLog(
                "Auleum: automatic %@ start failed: %@",
                trigger.rawValue,
                response.message
            )
            automationRetryAfter = Date().addingTimeInterval(30)
        }
        return response.ok
    }

    func resetAutomationState() {
        scheduleWasInside = false
        idleTriggerArmed = true
        automationRetryAfter = .distantPast
        if config.idleAutoVeilEnabled || config.scheduleEnabled {
            startAutomationScheduler()
        } else {
            stopAutomationScheduler()
        }
    }
}
