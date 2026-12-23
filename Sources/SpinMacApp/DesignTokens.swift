import SpinMacCore
import SwiftUI

/// Progressive macOS 26 Liquid Glass surface with automatic `.ultraThinMaterial` fallback on macOS 14–15.
struct AdaptiveGlassSurface: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape)
        }
        #else
        content.background(.ultraThinMaterial, in: shape)
        #endif
    }
}

/// Crisp Apple Control Center card surface with subtle hairline rim.
struct ControlCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 11

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(Color.primary.opacity(0.042), in: shape)
            .overlay(
                shape.strokeBorder(Color.primary.opacity(0.075), lineWidth: 0.6)
            )
    }
}

/// Reusable 4-way angle selector with sliding spring pill and hover micro-interaction.
struct AngleSegmentedControl: View {
    let selectedAngle: SpinAngle
    let l10n: L10n
    var tint: Color = .accentColor
    var compact: Bool = false
    let onSelect: (SpinAngle) -> Void

    @Namespace private var selectionNS
    @State private var hoveredAngle: SpinAngle?

    var body: some View {
        HStack(spacing: 4) {
            ForEach(SpinAngle.allCases) { angle in
                let isSelected = selectedAngle == angle
                let isHovered = hoveredAngle == angle && !isSelected

                Button {
                    onSelect(angle)
                } label: {
                    VStack(spacing: compact ? 0.5 : 1.5) {
                        Text(angle.label)
                            .font(.system(size: compact ? 11.5 : 12.5, weight: isSelected ? .semibold : .medium, design: .rounded))
                            .monospacedDigit()
                        Text(l10n.shortName(for: angle))
                            .font(.system(size: compact ? 9 : 9.5, weight: .regular))
                            .opacity(isSelected ? 0.92 : 0.62)
                    }
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, compact ? 5.5 : 7)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(tint)
                                .matchedGeometryEffect(id: "angle-pill", in: selectionNS)
                                .shadow(color: tint.opacity(0.28), radius: 3, y: 1)
                        } else if isHovered {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.primary.opacity(0.055))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredAngle = hovering ? angle : (hoveredAngle == angle ? nil : hoveredAngle)
                }
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.05), lineWidth: 0.5)
        )
        .animation(.spring(response: 0.3, dampingFraction: 0.86), value: selectedAngle)
    }
}

/// Restrained Apple Control Center multi-display target switcher:
/// - 2 displays: direct 1-click split pill showing both displays' icons, names, and live rotation angles at a glance.
/// - 3+ displays: full-width selector card opening a native menu with every connected display and main-display badge.
struct TargetDisplaySwitcher: View {
    let displays: [DisplayDescriptor]
    let selectedDisplayID: CGDirectDisplayID
    let l10n: L10n
    let onSelect: (CGDirectDisplayID) -> Void

    @Namespace private var displayNS
    @State private var hoveredID: CGDirectDisplayID?

    var body: some View {
        if displays.count == 2 {
            twoDisplaySegmentedBar
        } else if displays.count > 2 {
            multiDisplayMenuBar
        }
    }

    private var twoDisplaySegmentedBar: some View {
        HStack(spacing: 4) {
            ForEach(displays) { display in
                let isSelected = display.id == selectedDisplayID
                let isHovered = hoveredID == display.id && !isSelected
                let isRotated = display.currentAngle != .deg0

                Button {
                    onSelect(display.id)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: display.isBuiltIn ? "laptopcomputer" : "display")
                            .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)

                        Text(l10n.displayName(for: display))
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Spacer(minLength: 2)

                        Text(display.currentAngle.label)
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(
                                isRotated ? Color.accentColor
                                    : (isSelected ? Color.secondary : Color.secondary.opacity(0.65))
                            )
                    }
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                .fill(Color.primary.opacity(0.095))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                        .strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 0.75)
                                )
                                .matchedGeometryEffect(id: "target-display-pill", in: displayNS)
                        } else if isHovered {
                            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                .fill(Color.primary.opacity(0.045))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredID = hovering ? display.id : (hoveredID == display.id ? nil : hoveredID)
                }
                .help(l10n.displayMenuTitle(for: display))
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.065), lineWidth: 0.5)
        )
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: selectedDisplayID)
    }

    private var multiDisplayMenuBar: some View {
        let active = displays.first(where: { $0.id == selectedDisplayID }) ?? displays.first
        return Menu {
            ForEach(displays) { display in
                Button {
                    onSelect(display.id)
                } label: {
                    HStack {
                        Image(systemName: display.isBuiltIn ? "laptopcomputer" : "display")
                        Text(l10n.displayMenuTitle(for: display))
                        if display.id == selectedDisplayID {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: (active?.isBuiltIn ?? true) ? "laptopcomputer" : "display")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentColor)

                Text(active.map { l10n.displayName(for: $0) } ?? l10n.t("display.builtin"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let active, !active.isBuiltIn && active.isMain {
                    Text(l10n.t("display.mainBadge"))
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }

                Spacer(minLength: 4)

                Text(l10n.t("popover.display.multiCount", displays.count))
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6.5)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6)
            )
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help(l10n.t("popover.display.switchHelp"))
    }
}

/// Subtle macOS hover footer/toolbar button style.
struct SubtleHoverButtonStyle: ButtonStyle {
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.11 : (isHovering ? 0.065 : 0)))
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
            .onHover { isHovering = $0 }
    }
}
