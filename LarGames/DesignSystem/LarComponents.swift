import LarGamesCore
import SwiftUI

// MARK: - Surfaces

extension View {
    /// The one card surface: a quiet fill with a hairline edge.
    func larCard(
        padding: CGFloat = LarSpacing.control,
        cornerRadius: CGFloat = LarMetrics.cardCornerRadius,
        isSelected: Bool = false
    ) -> some View {
        self
            .padding(padding)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(isSelected ? AnyShapeStyle(LarColor.accent.opacity(0.14)) : AnyShapeStyle(LarColor.surface))
                    .strokeBorder(
                        isSelected ? LarColor.accent : LarColor.separator,
                        lineWidth: isSelected ? 1.5 : 0.5
                    )
            }
    }
}

/// Rows on one card with an inset hairline between them.
struct LarRowGroup<Content: View>: View {
    var dividerInset: CGFloat = LarSpacing.control
    /// For a list long enough that only the rows in sight should be built.
    var isLazy = false
    @ViewBuilder let content: Content

    var body: some View {
        Group(subviews: content) { rows in
            if isLazy {
                LazyVStack(spacing: 0) { stacked(rows) }
            } else {
                VStack(spacing: 0) { stacked(rows) }
            }
        }
        .larCard(padding: 0)
    }

    private func stacked(_ rows: SubviewsCollection) -> some View {
        ForEach(rows) { row in
            row
                .padding(.horizontal, LarSpacing.control)
                .padding(.vertical, LarSpacing.standard)
                .frame(maxWidth: .infinity, alignment: .leading)
            if row.id != rows.last?.id {
                Divider().padding(.leading, dividerInset)
            }
        }
    }
}

/// A scrolling page of sections with the shared inset, width and edge effect.
struct LarPage<Content: View>: View {
    var maxWidth: CGFloat? = LarMetrics.readableWidth
    var spacing: CGFloat = LarSpacing.page
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing) { content }
                .frame(maxWidth: maxWidth ?? .infinity, alignment: .leading)
                .padding(.horizontal, maxWidth == nil ? 0 : LarSpacing.page)
                .padding(.top, LarSpacing.control)
                .padding(.bottom, LarSpacing.page)
                .frame(maxWidth: .infinity, alignment: .top)
        }
        .scrollEdgeEffectStyle(.soft, for: .all)
    }
}

// MARK: - Text

private struct LarSectionTitle: View {
    let text: String

    var body: some View {
        Text(text).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
    }
}

/// A section's title, with an optional note under it and controls at the trailing end.
struct LarSectionHeader<Accessory: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder let accessory: Accessory

    init(_ title: String, subtitle: String? = nil, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.subtitle = subtitle
        self.accessory = accessory()
    }

    var body: some View {
        HStack(spacing: LarSpacing.standard) {
            VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                LarSectionTitle(text: title)
                if let subtitle {
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: LarSpacing.standard)
            accessory
        }
        // As tall with controls as without, so headers side by side line up.
        .frame(minHeight: 28)
    }
}

extension LarSectionHeader where Accessory == EmptyView {
    init(_ title: String, subtitle: String? = nil) {
        self.init(title, subtitle: subtitle) { EmptyView() }
    }
}

/// A section's title that opens the page with all of it.
struct LarSectionLink: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: LarSpacing.compact) {
                LarSectionTitle(text: title)
                Image(systemName: "chevron.forward").font(.subheadline.weight(.bold)).foregroundStyle(.secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// A short state beside a title, such as Ready or Update Available.
struct LarTag: View {
    let text: String
    var systemImage: String?
    var tint: Color = .secondary

    init(_ text: String, systemImage: String? = nil, tint: Color = .secondary) {
        self.text = text
        self.systemImage = systemImage
        self.tint = tint
    }

    var body: some View {
        HStack(spacing: LarSpacing.compact) {
            if let systemImage { Image(systemName: systemImage) }
            Text(text)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(tint)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, LarSpacing.related)
        .padding(.vertical, 3)
        .background(tint.opacity(0.14), in: .capsule)
    }
}

/// A figure with its name above it and an optional note below.
struct LarStat: View {
    let title: String
    let value: String
    var caption: String?

    var body: some View {
        VStack(alignment: .leading, spacing: LarSpacing.hairline) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold)).fontDesign(.rounded).monospacedDigit()
            if let caption {
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Figures side by side on one card, divided by hairlines.
struct LarStatRow<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Group(subviews: content) { stats in
            HStack(alignment: .top, spacing: LarSpacing.control) {
                ForEach(stats) { stat in
                    stat
                    if stat.id != stats.last?.id { Divider() }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .larCard()
    }
}

/// A fact's name and value on one line, as an inspector lists them.
struct LarFactRow<Value: View>: View {
    let title: String
    @ViewBuilder let value: Value

    init(_ title: String, @ViewBuilder value: () -> Value) {
        self.title = title
        self.value = value()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: LarSpacing.standard) {
            Text(title).foregroundStyle(.secondary).fixedSize()
            Spacer(minLength: LarSpacing.related)
            value.multilineTextAlignment(.trailing)
        }
        .font(.callout)
    }
}

extension LarFactRow where Value == Text {
    init(_ title: String, _ value: String) {
        self.init(title) { Text(value) }
    }
}

/// What something is and how it stands, with its controls at the trailing end, as a setting or an account has them.
struct LarActionRow<Trailing: View>: View {
    let title: String
    var detail: String?
    var systemImage: String?
    var tag: LarTag?
    @ViewBuilder let trailing: Trailing

    init(
        _ title: String, detail: String? = nil, systemImage: String? = nil, tag: LarTag? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.detail = detail
        self.systemImage = systemImage
        self.tag = tag
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: LarSpacing.standard) {
            if let systemImage { LarIconTile(systemImage: systemImage) }
            VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                HStack(spacing: LarSpacing.related) {
                    Text(title)
                    tag
                }
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: LarSpacing.standard)
            HStack(spacing: LarSpacing.related) { trailing }
                .controlSize(.small)
                .fixedSize()
        }
    }
}

/// One of a few choices shown by a picture of it, with its name and what it means below.
struct LarChoiceCard<Preview: View>: View {
    let title: String
    let detail: String
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder let preview: Preview

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: LarSpacing.standard) {
                preview.clipShape(.rect(cornerRadius: LarMetrics.smallCornerRadius, style: .continuous))
                VStack(alignment: .leading, spacing: LarSpacing.compact) {
                    HStack(alignment: .firstTextBaseline, spacing: LarSpacing.related) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isSelected ? LarColor.accent : .secondary)
                        Text(title)
                            .fontWeight(.semibold)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.callout)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .larCard(padding: LarSpacing.standard, isSelected: isSelected)
            .contentShape(.rect(cornerRadius: LarMetrics.cardCornerRadius))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Symbols and progress

/// A symbol on a soft rounded tile, leading a card or a row.
struct LarIconTile: View {
    let systemImage: String
    var tint: Color = LarColor.accent
    var size: CGFloat = 36

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(
                tint.opacity(0.14),
                in: .rect(cornerRadius: LarMetrics.artworkCornerRadius(side: size), style: .continuous)
            )
            .accessibilityHidden(true)
    }
}

/// A platform's silhouette on its own color, leading a card or a row.
struct LarPlatformTile: View {
    let system: PlatformSystem
    var size: CGFloat = 40

    var body: some View {
        let palette = CollectorPalette.swatch(for: system.rawValue)
        PlatformGlyphView(system: system, size: size * 0.55, color: .white.opacity(0.92))
            .frame(width: size, height: size)
            .background(
                LinearGradient(colors: [palette.top, palette.bottom], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: .rect(cornerRadius: LarMetrics.artworkCornerRadius(side: size), style: .continuous)
            )
            .accessibilityHidden(true)
    }
}

struct LarProgressBar: View {
    let value: Double
    var tint: Color = LarColor.accent
    var height: CGFloat = 6

    var body: some View {
        let fraction = min(max(value, 0), 1)
        Capsule()
            .fill(LarColor.track)
            .overlay { LeadingCapsule(fraction: fraction).fill(tint) }
            .frame(height: height)
            .accessibilityElement()
            .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
    }
}

/// A capsule over the leading part of its space, never narrower than its own round end.
private struct LeadingCapsule: Shape {
    var fraction: Double

    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    func path(in rect: CGRect) -> Path {
        guard fraction > 0 else { return Path() }
        let width = max(rect.width * fraction, rect.height)
        return Path(
            roundedRect: CGRect(x: rect.minX, y: rect.minY, width: width, height: rect.height),
            cornerRadius: rect.height / 2
        )
    }
}

// MARK: - Notices

/// A message in the page about something in progress, done or wrong, with its actions at the trailing end.
struct LarNotice<Actions: View>: View {
    enum Kind { case progress, info, success, warning, critical }

    let kind: Kind
    let title: String
    var message: String?
    @ViewBuilder let actions: Actions

    init(_ kind: Kind, _ title: String, message: String? = nil, @ViewBuilder actions: () -> Actions) {
        self.kind = kind
        self.title = title
        self.message = message
        self.actions = actions()
    }

    private var tint: Color {
        switch kind {
        case .progress, .info: LarColor.accent
        case .success: LarColor.success
        case .warning: LarColor.warning
        case .critical: LarColor.critical
        }
    }

    private var symbol: String {
        switch kind {
        case .progress, .info: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .warning, .critical: "exclamationmark.triangle.fill"
        }
    }

    var body: some View {
        HStack(spacing: LarSpacing.standard) {
            if kind == .progress {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: symbol).foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                Text(title).font(.callout.weight(.medium))
                if let message {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: LarSpacing.standard)
            HStack(spacing: LarSpacing.related) { actions }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal, LarSpacing.control)
        .padding(.vertical, LarSpacing.standard)
        .background(
            tint.opacity(0.10),
            in: .rect(cornerRadius: LarMetrics.controlCornerRadius, style: .continuous)
        )
        .accessibilityElement(children: .contain)
    }
}

extension LarNotice where Actions == EmptyView {
    init(_ kind: Kind, _ title: String, message: String? = nil) {
        self.init(kind, title, message: message) { EmptyView() }
    }
}

// MARK: - Sheets

/// A sheet's shared frame: a title, a scrolling or fixed body and a bar of buttons.
struct LarSheet<Leading: View, Content: View, Footer: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder let leading: Leading
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer

    init(
        _ title: String, subtitle: String? = nil,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder content: () -> Content,
        @ViewBuilder footer: () -> Footer
    ) {
        self.title = title
        self.subtitle = subtitle
        self.leading = leading()
        self.content = content()
        self.footer = footer()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: LarSpacing.standard) {
                leading
                VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                    Text(title).font(.title2.weight(.bold)).lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(LarSpacing.spacious)
            content
            Divider()
            HStack(spacing: LarSpacing.standard) { footer }
                .padding(.horizontal, LarSpacing.spacious)
                .padding(.vertical, LarSpacing.control)
        }
    }
}

extension LarSheet where Leading == EmptyView {
    init(
        _ title: String, subtitle: String? = nil,
        @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer
    ) {
        self.init(title, subtitle: subtitle, leading: { EmptyView() }, content: content, footer: footer)
    }
}
