import LarGamesCore
import SwiftUI

/// Interactive visual mockup showing how each `DisplayPolicy` appears on a Mac display.
struct DisplayPolicyPreviewCard: View {
    let policy: DisplayPolicy
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering = false

    private var accentColor: Color {
        Color(
            red: LarBrandGeometry.accentSRGB.r,
            green: LarBrandGeometry.accentSRGB.g,
            blue: LarBrandGeometry.accentSRGB.b
        )
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                displayMockup
                    .frame(height: 118)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(
                                isSelected ? accentColor : Color.primary.opacity(isHovering ? 0.25 : 0.12),
                                lineWidth: isSelected ? 2 : 1
                            )
                    )

                HStack(spacing: 6) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? accentColor : .secondary)
                        .font(.system(size: 13, weight: .semibold))
                    Text(policy.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                }

                Text(policy.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? accentColor.opacity(0.09) : Color.primary.opacity(0.03))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isSelected ? accentColor.opacity(0.7) : Color.primary.opacity(0.08),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) {
                isHovering = hovering
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    @ViewBuilder
    private var displayMockup: some View {
        ZStack {
            // Subtle macOS wallpaper backdrop
            LinearGradient(
                colors: [
                    Color(red: 0.12, green: 0.14, blue: 0.21),
                    Color(red: 0.08, green: 0.09, blue: 0.13),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            switch policy {
            case .desktopWindow:
                VStack(spacing: 0) {
                    menuBarStrip
                    Spacer(minLength: 8)
                    // Centered macOS game window with traffic lights
                    VStack(spacing: 0) {
                        HStack(spacing: 4) {
                            Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 5, height: 5)
                            Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 5, height: 5)
                            Circle().fill(Color(red: 0.15, green: 0.79, blue: 0.25)).frame(width: 5, height: 5)
                            Spacer()
                            RoundedRectangle(cornerRadius: 1).fill(Color.white.opacity(0.3)).frame(width: 30, height: 3)
                            Spacer()
                        }
                        .padding(.horizontal, 6)
                        .frame(height: 12)
                        .background(Color.white.opacity(0.10))

                        gameCanvas(badge: "Windowed")
                    }
                    .frame(width: 126, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
                    )
                    .shadow(color: .black.opacity(0.45), radius: 6, y: 3)
                    Spacer(minLength: 6)
                    dockStrip
                }

            case .fullscreenWithMenuBar:
                VStack(spacing: 0) {
                    menuBarStrip
                        .overlay(
                            Rectangle()
                                .fill(accentColor.opacity(0.35))
                                .frame(height: 1),
                            alignment: .bottom
                        )
                    gameCanvas(badge: "Menu Bar Visible")
                }

            case .couchFullscreen:
                ZStack(alignment: .bottom) {
                    gameCanvas(badge: "Edge-to-Edge")
                    HStack(spacing: 8) {
                        controllerPill("A", label: "Play")
                        controllerPill("B", label: "Back")
                        Spacer()
                        Image(systemName: "gamecontroller.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.45))
                }
            }
        }
    }

    private var menuBarStrip: some View {
        HStack(spacing: 5) {
            Circle().fill(Color.white.opacity(0.85)).frame(width: 4, height: 4)
            RoundedRectangle(cornerRadius: 1).fill(Color.white.opacity(0.6)).frame(width: 18, height: 2.5)
            RoundedRectangle(cornerRadius: 1).fill(Color.white.opacity(0.35)).frame(width: 14, height: 2.5)
            Spacer()
            RoundedRectangle(cornerRadius: 1).fill(Color.white.opacity(0.45)).frame(width: 10, height: 2.5)
            RoundedRectangle(cornerRadius: 1).fill(Color.white.opacity(0.7)).frame(width: 16, height: 2.5)
        }
        .padding(.horizontal, 7)
        .frame(height: 13)
        .background(Color.black.opacity(0.55))
    }

    private var dockStrip: some View {
        HStack(spacing: 4) {
            ForEach(0..<5, id: \.self) { idx in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(idx == 2 ? accentColor : Color.white.opacity(0.32))
                    .frame(width: 8, height: 8)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.white.opacity(0.14)))
        .padding(.bottom, 4)
    }

    private func gameCanvas(badge: String) -> some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.28, green: 0.14, blue: 0.22),
                    Color(red: 0.14, green: 0.18, blue: 0.34),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            // Subtle stylized mountain/horizon silhouette
            VStack {
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.65))
                    Text(badge)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.black.opacity(0.35)))
                Spacer()
            }
        }
    }

    private func controllerPill(_ button: String, label: String) -> some View {
        HStack(spacing: 3) {
            Text(button)
                .font(.system(size: 7, weight: .bold))
                .foregroundStyle(.black)
                .frame(width: 11, height: 11)
                .background(Circle().fill(Color.white.opacity(0.9)))
            Text(label)
                .font(.system(size: 7.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
        }
    }
}
