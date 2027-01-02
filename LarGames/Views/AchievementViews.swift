import LarGamesCore
import SwiftUI

/// An achievement's own badge, dimmed while it's locked, or a symbol for it without one.
struct AchievementBadge: View {
    let appState: AppState
    let achievement: AchievementRecord
    var size: CGFloat = 40
    @State private var image: NSImage?

    private var tint: Color {
        achievement.isHardcoreUnlocked ? LarColor.gold : achievement.isUnlocked ? LarColor.accent : .secondary
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LarMetrics.artworkCornerRadius(side: size), style: .continuous)
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .saturation(achievement.isUnlocked ? 1 : 0)
                    .opacity(achievement.isUnlocked ? 1 : 0.45)
            } else {
                Image(systemName: achievement.isUnlocked ? "trophy.fill" : "lock.fill")
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: size, height: size)
                    .background(tint.opacity(0.14))
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay {
            if achievement.isHardcoreUnlocked { shape.strokeBorder(LarColor.gold, lineWidth: 1.5) }
        }
        .task(id: achievement.iconURL) {
            guard let address = achievement.iconURL, let url = URL(string: address) else { return }
            image = await appState.loadRemotePreviewImage(from: url, maxPixelSize: 128)
        }
        .accessibilityHidden(true)
    }
}

/// An achievement in a list: its badge, what it's for and when it was earned.
struct AchievementRow: View {
    let appState: AppState
    let achievement: AchievementRecord
    /// The game it belongs to, in a list of more than one.
    var gameTitle: String?
    /// Sized to be read from across the room.
    var isLarge = false

    private var titleFont: Font { isLarge ? .title3 : .callout }
    private var detailFont: Font { isLarge ? .body : .caption }

    var body: some View {
        HStack(spacing: isLarge ? LarSpacing.control : LarSpacing.standard) {
            AchievementBadge(appState: appState, achievement: achievement, size: isLarge ? 56 : 40)
            VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                HStack(spacing: LarSpacing.related) {
                    Text(verbatim: achievement.title)
                        .font(titleFont.weight(.semibold))
                        .foregroundStyle(achievement.isUnlocked ? .primary : .secondary)
                        .larSingleLine()
                    if achievement.isHardcoreUnlocked { LarTag("Hardcore", tint: LarColor.gold) }
                }
                if let details {
                    Text(verbatim: details).font(detailFont).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: LarSpacing.standard)
            VStack(alignment: .trailing, spacing: LarSpacing.hairline) {
                if achievement.isUnlocked {
                    Text(unlockDay).font(titleFont)
                } else {
                    Text("Locked").font(titleFont).foregroundStyle(.tertiary)
                }
                if achievement.points > 0 {
                    Text("\(achievement.points) points").font(detailFont).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .fixedSize()
            .help(unlockTimes)
        }
        .accessibilityElement(children: .combine)
    }

    private var details: String? {
        let parts = [gameTitle, achievement.description].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// When exactly, and for RetroAchievements in which mode, as one can be earned in both.
    private var unlockTimes: String {
        func time(_ date: Date?, _ mode: String) -> String? {
            guard let date, date.timeIntervalSince1970 > 1000 else { return nil }
            let time = date.formatted(date: .abbreviated, time: .shortened)
            return achievement.provider == .retroAchievements ? "\(mode): \(time)" : time
        }
        return [time(achievement.hardcoreUnlockedAt, "Hardcore"), time(achievement.unlockedAt, "Softcore")]
            .compactMap { $0 }
            .joined(separator: "\n")
    }

    private var unlockDay: String {
        guard let date = achievement.latestUnlockDate, date.timeIntervalSince1970 > 1000 else { return "Unlocked" }
        return date.larDayTitle
    }
}
