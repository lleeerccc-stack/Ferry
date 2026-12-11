import SwiftUI
import AppKit

// MARK: - Design Tokens & Shared Modern macOS Components

enum FerryTheme {
    static let pagePadding: CGFloat = 16
    static let cardRadius: CGFloat = 12
    static let rowRadius: CGFloat = 8

    static var surfaceFill: Color { Color(nsColor: .controlBackgroundColor) }
    static var subtleSurface: Color { Color.primary.opacity(0.035) }
    static var hairline: Color { Color.primary.opacity(0.09) }
    static var hoverFill: Color { Color.primary.opacity(0.05) }

    /// Brand deep ocean gradient matching the Ferry app icon.
    static var brandGradient: LinearGradient {
        LinearGradient(
            colors: [Color(red: 0.08, green: 0.47, blue: 0.90),
                     Color(red: 0.03, green: 0.25, blue: 0.58)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static var runningGradient: LinearGradient {
        LinearGradient(
            colors: [Color(red: 0.14, green: 0.72, blue: 0.45),
                     Color(red: 0.08, green: 0.52, blue: 0.34)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// Semantic color for a formatted latency string (e.g. "84 ms", "超时", "…").
    static func delayColor(_ text: String) -> Color {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed == "…" { return .secondary }
        let digits = trimmed.prefix { $0.isNumber }
        if let ms = Int(digits) {
            if ms < 150 { return .green }
            if ms < 400 { return .orange }
            return .red
        }
        return .red
    }

    /// Semantic tint for a rule target (turns red if the referenced line was deleted).
    static func targetColor(_ target: Target, in profile: Profile) -> Color {
        switch target.kind {
        case .direct: return .secondary
        case .block: return .orange
        case .proxy: return profile.proxy(target.ref) == nil ? .red : .accentColor
        case .subscription: return profile.subscription(target.ref) == nil ? .red : .indigo
        case .chain: return profile.chain(target.ref) == nil ? .red : .teal
        }
    }

    /// Semantic tint for a resolved route label string.
    static func routeColor(_ label: String, hasError: Bool = false) -> Color {
        if hasError { return .red }
        if label == "直连" || label == "DIRECT" { return .secondary }
        if label == "屏蔽" || label == "REJECT" || label == "REJECT-DROP" { return .orange }
        return .accentColor
    }
}

/// Compact semantic capsule badge for routes, modes, and statuses.
struct RoutePill: View {
    var text: String
    var color: Color
    var icon: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(color == .secondary ? Color.secondary : color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule()
                .fill(color == .secondary ? Color.primary.opacity(0.06) : color.opacity(0.13))
        )
        .overlay(
            Capsule()
                .strokeBorder(color == .secondary ? Color.primary.opacity(0.08) : color.opacity(0.22), lineWidth: 0.5)
        )
    }
}

/// Soft squircle icon badge used in list rows and empty states.
struct IconBadge: View {
    var systemName: String
    var color: Color
    var size: CGFloat = 30
    var iconSize: CGFloat = 14

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(color.opacity(0.12))
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                        .strokeBorder(color.opacity(0.18), lineWidth: 0.5)
                )
            Image(systemName: systemName)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(color)
        }
        .frame(width: size, height: size)
    }
}

/// Consistent macOS sheet wrapper with title bar, dividers, and action footer.
struct SheetScaffold<Content: View, Footer: View>: View {
    var title: String
    var subtitle: String? = nil
    @ViewBuilder var content: () -> Content
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            HStack(spacing: 10) {
                footer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(FerryTheme.subtleSurface)
        }
    }
}

/// Subtle filter pill button (used inside views so we don't stack two segmented controls).
struct FilterPillButton: View {
    var title: String
    var count: Int? = nil
    var selected: Bool
    var tint: Color = .accentColor
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                if let count {
                    Text("\(count)")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(selected ? tint : .secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule().fill(selected ? tint.opacity(0.16) : Color.primary.opacity(0.07))
                        )
                }
            }
            .foregroundStyle(selected ? tint : .secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule().fill(selected ? tint.opacity(0.12) : Color.clear)
            )
            .overlay(
                Capsule().strokeBorder(selected ? tint.opacity(0.28) : FerryTheme.hairline, lineWidth: 0.75)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Subtle live status beacon dot with concentric glow ring when active.
struct StatusDot: View {
    var color: Color
    var active: Bool

    var body: some View {
        ZStack {
            if active {
                Circle()
                    .fill(color.opacity(0.22))
                    .frame(width: 14, height: 14)
            }
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
        }
        .frame(width: 14, height: 14)
    }
}


// MARK: - Double click without a SwiftUI gesture

/// Calls `action` when the row it sits behind is double-clicked.
/// A SwiftUI tap gesture on a List row swallows the mouse-down, which breaks drag-to-reorder,
/// so this only watches clicks and never takes them.
struct DoubleClickCatcher: NSViewRepresentable {
    var action: () -> Void

    func makeNSView(context: Context) -> Watcher { let v = Watcher(); v.action = action; return v }
    func updateNSView(_ v: Watcher, context: Context) { v.action = action }

    final class Watcher: NSView {
        var action: (() -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] e in
                guard let self, e.clickCount == 2, e.window === self.window, self.window?.attachedSheet == nil else { return e }
                let p = self.convert(e.locationInWindow, from: nil)
                guard self.bounds.contains(p) else { return e }
                // 双击的是开关、下拉这些控件时不算
                if let hit = self.window?.contentView?.hitTest(e.locationInWindow), hit is NSControl { return e }
                DispatchQueue.main.async { self.action?() }
                return e
            }
        }

        deinit { if let m = monitor { NSEvent.removeMonitor(m) } }
    }
}
