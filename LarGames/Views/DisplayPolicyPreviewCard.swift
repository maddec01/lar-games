import LarGamesCore
import SwiftUI

/// The display modes two by two, each drawn as it looks on a Mac's screen.
struct DisplayPolicyPicker: View {
    @Binding var selection: DisplayPolicy

    var body: some View {
        Grid(horizontalSpacing: LarSpacing.standard, verticalSpacing: LarSpacing.standard) {
            GridRow { card(.desktopWindow); card(.fullscreenWithMenuBar) }
            GridRow { card(.couchFullscreen); card(.entireScreen) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func card(_ policy: DisplayPolicy) -> some View {
        LarChoiceCard(title: policy.title, detail: policy.subtitle, isSelected: selection == policy) {
            selection = policy
        } preview: {
            DisplayPolicyMockup(policy: policy).frame(height: 116)
        }
    }
}

private struct DisplayPolicyMockup: View {
    let policy: DisplayPolicy

    var body: some View { displayMockup.accessibilityHidden(true) }

    @ViewBuilder
    private var displayMockup: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.11, green: 0.14, blue: 0.22),
                    Color(red: 0.08, green: 0.09, blue: 0.14),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            switch policy {
            case .desktopWindow:
                VStack(spacing: 0) {
                    menuBarStrip
                    Spacer(minLength: 7)
                    VStack(spacing: 0) {
                        HStack(spacing: 3.5) {
                            Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 5, height: 5)
                            Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 5, height: 5)
                            Circle().fill(Color(red: 0.15, green: 0.79, blue: 0.25)).frame(width: 5, height: 5)
                            Spacer()
                            RoundedRectangle(cornerRadius: 1).fill(Color.white.opacity(0.32)).frame(width: 30, height: 2.5)
                            Spacer()
                        }
                        .padding(.horizontal, 6)
                        .frame(height: 12)
                        .background(Color.white.opacity(0.12))

                        gameCanvas(badge: "Windowed")
                    }
                    .frame(width: 126, height: 74)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75)
                    )
                    .shadow(color: .black.opacity(0.45), radius: 6, y: 3)
                    Spacer(minLength: 5)
                    dockStrip
                }

            case .fullscreenWithMenuBar:
                VStack(spacing: 0) {
                    menuBarStrip
                        .overlay(
                            Rectangle()
                                .fill(LarColor.accent.opacity(0.55))
                                .frame(height: 1),
                            alignment: .bottom
                        )
                    gameCanvas(badge: "Menu Bar Visible")
                }

            case .entireScreen:
                ZStack(alignment: .top) {
                    gameCanvas(badge: "Every Pixel")
                    cameraNotch
                }

            case .couchFullscreen:
                ZStack(alignment: .bottom) {
                    VStack(spacing: 0) {
                        Color.black.frame(height: 13).overlay(alignment: .top) { cameraNotch }
                        gameCanvas(badge: "No Menu Bar")
                    }
                    HStack(spacing: 8) {
                        controllerPill("A", label: "Play")
                        controllerPill("B", label: "Back")
                        Spacer()
                        Image(systemName: "gamecontroller.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.white.opacity(0.80))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.48))
                }
            }
        }
    }

    private var cameraNotch: some View {
        UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4)
            .fill(.black)
            .frame(width: 34, height: 10)
    }

    private var menuBarStrip: some View {
        HStack(spacing: 5) {
            Circle().fill(Color.white.opacity(0.88)).frame(width: 4, height: 4)
            RoundedRectangle(cornerRadius: 1).fill(Color.white.opacity(0.62)).frame(width: 18, height: 2.5)
            RoundedRectangle(cornerRadius: 1).fill(Color.white.opacity(0.36)).frame(width: 14, height: 2.5)
            Spacer()
            RoundedRectangle(cornerRadius: 1).fill(Color.white.opacity(0.45)).frame(width: 10, height: 2.5)
            RoundedRectangle(cornerRadius: 1).fill(Color.white.opacity(0.74)).frame(width: 16, height: 2.5)
        }
        .padding(.horizontal, 7)
        .frame(height: 13)
        .background(Color.black.opacity(0.58))
    }

    private var dockStrip: some View {
        HStack(spacing: 4) {
            ForEach(0..<5, id: \.self) { idx in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(idx == 2 ? LarColor.accent : Color.white.opacity(0.34))
                    .frame(width: 8, height: 8)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.white.opacity(0.15)))
        .padding(.bottom, 4)
    }

    private func gameCanvas(badge: String) -> some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.30, green: 0.14, blue: 0.23),
                    Color(red: 0.14, green: 0.18, blue: 0.35),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack {
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.72))
                    Text(badge)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.94))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule()
                        .fill(Color.black.opacity(0.38))
                        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
                )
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
                .background(Circle().fill(Color.white.opacity(0.92)))
            Text(label)
                .font(.system(size: 7.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.88))
        }
    }
}
