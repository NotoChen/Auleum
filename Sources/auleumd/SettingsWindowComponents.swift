import AppKit
import AuleumKit

enum SettingsPage: CaseIterable {
    case general
    case automation
    case scenes
    case updates
    case permissions
    case diagnostics

    var title: String {
        switch self {
        case .general: return "幕帘"
        case .automation: return "自动化"
        case .scenes: return "场景"
        case .updates: return "更新"
        case .permissions: return "权限"
        case .diagnostics: return "诊断"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "rectangle.inset.filled"
        case .automation: return "clock.badge.checkmark"
        case .scenes: return "rectangle.3.group"
        case .updates: return "arrow.triangle.2.circlepath"
        case .permissions: return "checkmark.shield"
        case .diagnostics: return "stethoscope"
        }
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

final class PermissionStateRowView: NSView {
    private let tile: AuleumIconTile
    private let pill: AuleumStatusPillView
    private let detail: NSTextField

    init(symbol: String, title: String, detail: String, granted: Bool) {
        tile = AuleumIconTile(
            symbol: symbol,
            color: granted ? AuleumTheme.success : AuleumTheme.warning,
            size: 38
        )
        pill = AuleumStatusPillView(
            text: granted ? "已授权" : "未授权",
            color: granted ? AuleumTheme.success : AuleumTheme.warning
        )
        self.detail = AuleumTheme.label(
            detail,
            size: 10.5,
            color: AuleumTheme.secondaryInk
        )
        super.init(frame: .zero)
        let titleLabel = AuleumTheme.label(title, size: 12.5, weight: .semibold)
        let textStack = AuleumTheme.stack([titleLabel, self.detail], spacing: 3)
        let row = AuleumTheme.stack(
            [tile, textStack, pill],
            orientation: .horizontal,
            spacing: 14,
            alignment: .centerY
        )
        textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        pill.setContentHuggingPriority(.required, for: .horizontal)
        addSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 58),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setGranted(_ granted: Bool) {
        tile.setColor(granted ? AuleumTheme.success : AuleumTheme.warning)
        pill.update(
            text: granted ? "已授权" : "未授权",
            color: granted ? AuleumTheme.success : AuleumTheme.warning
        )
    }
}
