import AppKit
import LarGamesCore
import SwiftUI
import UniformTypeIdentifiers

/// Native macOS per-game Change Artwork picker sheet:
/// - Switch across all 4 slots (`Cover`, `Hero Backdrop`, `Logo`, `Icon`) with structured cancellation
/// - Preview active artwork at natural proportions (zero cropping), provider source, dimensions, and `Reset to Auto`
/// - Drag-and-drop or browse a custom local image override bound to the initiating slot
/// - Browse and one-click apply candidates routed strictly through the guarded HTTPS client
struct ChangeArtworkSheet: View {
    @Bindable var appState: AppState
    let gameID: String
    let fallbackGame: LibraryGame
    var initialSlot: ArtworkSlot = .cover
    var previewCandidates: [ArtworkCandidate]? = nil
    var initialStatusBanner: String? = nil
    var initialErrorBanner: String? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedSlot: ArtworkSlot
    @State private var refreshNonce: Int = 0
    @State private var candidates: [ArtworkCandidate] = []
    @State private var providerErrors: [ArtworkProviderID: String] = [:]
    @State private var isLoadingCandidates = false
    @State private var isApplying = false
    @State private var isDropTargeted = false
    @State private var statusBanner: String?
    @State private var errorBanner: String?
    @State private var currentSlotImage: NSImage?

    init(
        appState: AppState,
        libraryGame: LibraryGame,
        initialSlot: ArtworkSlot = .cover,
        previewCandidates: [ArtworkCandidate]? = nil,
        initialStatusBanner: String? = nil,
        initialErrorBanner: String? = nil
    ) {
        self.appState = appState
        self.gameID = libraryGame.id
        self.fallbackGame = libraryGame
        self.initialSlot = initialSlot
        self.previewCandidates = previewCandidates
        self.initialStatusBanner = initialStatusBanner
        self.initialErrorBanner = initialErrorBanner
        _selectedSlot = State(initialValue: initialSlot)
        _statusBanner = State(initialValue: initialStatusBanner)
        _errorBanner = State(initialValue: initialErrorBanner)
    }

    private var currentGame: LibraryGame {
        appState.games.first(where: { $0.id == gameID }) ?? fallbackGame
    }

    private var currentRecord: GameArtworkRecord? {
        currentGame.artwork[selectedSlot]
    }

    private var currentLocalPath: String? {
        LocalImageCache.resolveLocalPath(for: currentRecord, cacheRoot: appState.paths.artworkCacheDirectory)
    }

    private var accentColor: Color {
        LarTheme.accent(for: colorScheme)
    }

    private var visibleCandidatesForSelectedSlot: [ArtworkCandidate] {
        candidates.filter { $0.slot == selectedSlot }
    }

    private var isBusyMutating: Bool {
        isApplying || appState.isScrapingArtwork
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            VStack(spacing: 14) {
                Picker("Artwork Slot", selection: $selectedSlot) {
                    ForEach(ArtworkSlot.allCases) { slot in
                        Text(slot.displayName).tag(slot)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if let errorBanner {
                    inlineNotice(errorBanner, isError: true)
                } else if let statusBanner {
                    inlineNotice(statusBanner, isError: false)
                }

                currentAndDropzoneSection
                candidatesSection
            }
            .padding(18)

            Divider()
            footerBar
        }
        .frame(width: 740, height: 670)
        .task(id: "\(selectedSlot.rawValue)|\(currentLocalPath ?? "none")|\(currentRecord?.updatedAt.timeIntervalSince1970 ?? 0)") {
            await loadCurrentSlotPreview()
        }
        .task(id: "\(selectedSlot.rawValue)|\(refreshNonce)") {
            await loadCandidates(for: selectedSlot)
        }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            PlatformGlyphView(system: currentGame.game.platformSystem, size: 18)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(currentGame.game.title)
                    .font(.headline)
                    .lineLimit(1)
                Text("\(currentGame.game.platformSystem.displayName) · Artwork")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Task { await performScrapeAll() }
            } label: {
                Label(
                    appState.isScrapingArtwork ? "Refreshing…" : "Refresh All Artwork",
                    systemImage: "sparkles"
                )
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isApplying || appState.isScrapingArtwork)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
    }

    private func inlineNotice(_ message: String, isError: Bool) -> some View {
        let tint: Color = isError
            ? (colorScheme == .dark ? .orange : Color(red: 0.68, green: 0.30, blue: 0.0))
            : (colorScheme == .dark ? .green : Color(red: 0.06, green: 0.44, blue: 0.18))
        return HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(tint)
            Text(message)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer()
            Button {
                errorBanner = nil
                statusBanner = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tint.opacity(colorScheme == .dark ? 0.16 : 0.10))
        )
    }

    private var currentAndDropzoneSection: some View {
        HStack(spacing: 14) {
            // Current slot preview card
            HStack(spacing: 14) {
                currentSlotPreviewFrame

                VStack(alignment: .leading, spacing: 5) {
                    Text("Current \(selectedSlot.displayName)")
                        .font(.subheadline.weight(.semibold))
                    if let record = currentRecord {
                        HStack(spacing: 6) {
                            Text(ArtworkProviderID(rawValue: record.providerID)?.displayName ?? record.providerID)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            if record.isUserOverride {
                                Text("Custom")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(accentColor)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(accentColor.opacity(colorScheme == .dark ? 0.22 : 0.12)))
                            }
                        }
                        if let w = record.width, let h = record.height, w > 0, h > 0 {
                            Text(verbatim: "\(w) × \(h) px")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("Using fallback presentation")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 4)

                    if currentRecord != nil {
                        Button("Reset to Auto") {
                            let targetSlot = selectedSlot
                            Task { await performResetSlot(targetSlot) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isBusyMutating)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 126)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.85))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )

            // Drag-and-drop custom image override dropzone
            VStack(spacing: 8) {
                Image(systemName: isDropTargeted ? "arrow.down.doc.fill" : "photo.badge.plus")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(isDropTargeted ? accentColor : .secondary)

                Text("Drop a local image here")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)

                Button("Choose Image…") {
                    chooseLocalImage(for: selectedSlot)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusyMutating)
            }
            .frame(width: 244, height: 126)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        isDropTargeted
                            ? accentColor.opacity(colorScheme == .dark ? 0.20 : 0.10)
                            : Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.40 : 0.65)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        isDropTargeted ? accentColor : Color.primary.opacity(0.18),
                        style: StrokeStyle(lineWidth: isDropTargeted ? 1.8 : 1, dash: [5, 4])
                    )
            )
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                guard !isBusyMutating else { return false }
                let targetSlot = selectedSlot
                return handleDrop(providers: providers, for: targetSlot)
            }
        }
    }

    private var currentSlotPreviewFrame: some View {
        let previewWidth: CGFloat = switch selectedSlot {
        case .cover: 72
        case .hero: 176
        case .logo: 144
        case .icon: 92
        }
        let previewHeight: CGFloat = switch selectedSlot {
        case .hero: 84
        default: 100
        }

        return Color.clear
            .frame(width: previewWidth, height: previewHeight)
            .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06))
            .overlay {
                if let currentSlotImage {
                    Image(nsImage: currentSlotImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .padding(selectedSlot == .logo ? 6 : 2)
                } else {
                    PlatformGlyphView(system: currentGame.game.platformSystem, size: 28)
                        .foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
            )
    }

    private var candidatesSection: some View {
        let slotCandidates = visibleCandidatesForSelectedSlot
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Available Candidates")
                    .font(.subheadline.weight(.semibold))
                if !slotCandidates.isEmpty {
                    Text(verbatim: "\(slotCandidates.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isLoadingCandidates {
                    ProgressView()
                        .controlSize(.small)
                }
                Button {
                    refreshNonce += 1
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isLoadingCandidates || isApplying)
            }

            if !providerErrors.isEmpty {
                let summary = providerErrors
                    .sorted { $0.key.rawValue < $1.key.rawValue }
                    .map { "\($0.key.displayName): \($0.value)" }
                    .joined(separator: " · ")
                Text("Some providers did not respond: \(summary)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Group {
                if isLoadingCandidates && slotCandidates.isEmpty {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Searching enabled artwork providers…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if slotCandidates.isEmpty {
                    ContentUnavailableView(
                        "No Candidates Found",
                        systemImage: "photo.on.rectangle.angled",
                        description: Text("Drop a local image above, or enable additional providers in Settings → Artwork.")
                    )
                } else {
                    let columns = candidateColumns(for: selectedSlot)
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(slotCandidates) { candidate in
                                CandidateThumbnailCard(
                                    appState: appState,
                                    candidate: candidate,
                                    slot: candidate.slot,
                                    isCurrent: isCandidateCurrentlyApplied(candidate),
                                    isApplying: isBusyMutating
                                ) {
                                    Task { await performApplyCandidate(candidate) }
                                }
                            }
                        }
                        .padding(12)
                    }
                    .scrollIndicators(.visible)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.35 : 0.60))
            // Clip scrolled content cleanly inside the rounded container BEFORE stroking its border.
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
    }

    private func candidateColumns(for slot: ArtworkSlot) -> [GridItem] {
        switch slot {
        case .hero, .logo:
            return [
                GridItem(.flexible(), spacing: 12),
                GridItem(.flexible(), spacing: 12),
            ]
        case .cover, .icon:
            return [GridItem(.adaptive(minimum: 146, maximum: 184), spacing: 12)]
        }
    }

    private var footerBar: some View {
        HStack {
            if isApplying {
                ProgressView()
                    .controlSize(.small)
                Text("Applying artwork…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("All artwork is downsampled and cached strictly locally.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
                .tint(LarTheme.brandFill)
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
    }

    private func isCandidateCurrentlyApplied(_ candidate: ArtworkCandidate) -> Bool {
        guard let record = currentGame.artwork[candidate.slot] else { return false }
        return record.sourceURL == candidate.sourceReferenceString
    }

    private func loadCurrentSlotPreview() async {
        guard let record = currentRecord else {
            currentSlotImage = nil
            return
        }
        let token = "\(currentLocalPath ?? "none")|\(record.updatedAt.timeIntervalSince1970)"
        let img = await LocalImageCache.shared.loadArtworkThumbnail(
            for: record,
            cacheRoot: appState.paths.artworkCacheDirectory,
            maxPixelSize: 520,
            versionToken: token
        )
        guard !Task.isCancelled else { return }
        currentSlotImage = img
    }

    private func loadCandidates(for targetSlot: ArtworkSlot) async {
        // Clear previous slot candidates immediately so stale cards from another slot are never clickable.
        candidates = []
        providerErrors = [:]
        if initialErrorBanner == nil { errorBanner = nil }

        if let previewCandidates {
            candidates = previewCandidates.filter { $0.slot == targetSlot }
            isLoadingCandidates = false
            return
        }

        isLoadingCandidates = true
        let report = await appState.fetchArtworkCandidates(for: currentGame, slot: targetSlot)
        guard !Task.isCancelled, targetSlot == selectedSlot else { return }
        candidates = report.candidates.filter { $0.slot == targetSlot }
        providerErrors = report.providerErrors
        isLoadingCandidates = false
    }

    private func performApplyCandidate(_ candidate: ArtworkCandidate) async {
        isApplying = true
        errorBanner = nil
        statusBanner = nil
        defer { isApplying = false }

        if let err = await appState.applyArtworkCandidate(candidate, for: currentGame, isUserOverride: true) {
            errorBanner = err
        } else {
            statusBanner = "Updated \(candidate.slot.displayName.lowercased()) from \(candidate.providerID.displayName)."
        }
    }

    private func performResetSlot(_ targetSlot: ArtworkSlot) async {
        isApplying = true
        errorBanner = nil
        statusBanner = nil
        defer { isApplying = false }

        if let err = await appState.resetArtworkSlot(targetSlot, for: currentGame) {
            errorBanner = err
        } else {
            statusBanner = "Reset \(targetSlot.displayName.lowercased()) to automatic selection."
            if targetSlot == selectedSlot {
                refreshNonce += 1
            }
        }
    }

    private func performScrapeAll() async {
        errorBanner = nil
        statusBanner = nil
        guard let summary = await appState.scrapeArtwork(for: currentGame) else { return }
        if summary.updatedSlots.isEmpty {
            statusBanner = summary.skippedUserOverrides.isEmpty
                ? "No new artwork found from enabled providers."
                : "Kept your custom overrides (\(summary.skippedUserOverrides.map(\.displayName).joined(separator: ", ")))."
        } else {
            statusBanner = "Updated \(summary.updatedSlots.map(\.displayName).joined(separator: ", "))."
        }
    }

    private func chooseLocalImage(for targetSlot: ArtworkSlot) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg, .webP, .heic, .tiff, .icns]
        panel.prompt = "Set \(targetSlot.displayName)"
        if panel.runModal() == .OK, let url = panel.url {
            Task { await applyDroppedOrPickedFile(url, for: targetSlot) }
        }
    }

    private func handleDrop(providers: [NSItemProvider], for targetSlot: ArtworkSlot) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            errorBanner = "Drop a local PNG, JPEG, WebP, HEIC, TIFF, or ICNS image file."
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, loadError in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else if let direct = item as? URL {
                url = direct
            } else {
                url = nil
            }
            Task { @MainActor in
                guard let url, url.isFileURL else {
                    errorBanner = loadError?.localizedDescription ?? "Could not read the dropped file."
                    return
                }
                await applyDroppedOrPickedFile(url, for: targetSlot)
            }
        }
        return true
    }

    private func applyDroppedOrPickedFile(_ url: URL, for targetSlot: ArtworkSlot) async {
        isApplying = true
        errorBanner = nil
        statusBanner = nil
        defer { isApplying = false }

        if let err = await appState.applyCustomArtworkFile(url: url, for: currentGame, slot: targetSlot) {
            errorBanner = err
        } else {
            statusBanner = "Applied custom \(targetSlot.displayName.lowercased()) override."
        }
    }
}

private struct CandidateThumbnailCard: View {
    let appState: AppState
    let candidate: ArtworkCandidate
    let slot: ArtworkSlot
    let isCurrent: Bool
    let isApplying: Bool
    let onSelect: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var loadedImage: NSImage?
    @State private var loadFailed = false
    @State private var isHovered = false

    private var accentColor: Color {
        LarTheme.accent(for: colorScheme)
    }

    private var previewHeight: CGFloat {
        switch slot {
        case .cover: return 196
        case .hero: return 108
        case .logo: return 94
        case .icon: return 118
        }
    }

    private var isBusyMutating: Bool {
        isApplying || appState.isScrapingArtwork
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 7) {
                // Constrain strictly via `Color.clear` + `.overlay` so wide 16:9 / 3:1 thumbnails
                // never push outside their LazyVGrid column bounds.
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: previewHeight)
                    .background(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.06))
                    .overlay {
                        thumbnailContent
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(alignment: .topTrailing) {
                        if isCurrent {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(.white, accentColor)
                                .padding(6)
                        }
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                isCurrent ? accentColor : (isHovered ? accentColor.opacity(0.65) : Color.primary.opacity(0.10)),
                                lineWidth: isCurrent ? 2 : 1
                            )
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(candidate.providerID.displayName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(candidate.label)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let w = candidate.width, let h = candidate.height, w > 0, h > 0 {
                        Text(verbatim: "\(w) × \(h) px")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        isCurrent
                            ? accentColor.opacity(colorScheme == .dark ? 0.14 : 0.08)
                            : Color(nsColor: .controlBackgroundColor).opacity(isHovered ? 0.95 : 0.72)
                    )
            )
            .clipped()
        }
        .buttonStyle(.plain)
        .disabled(isApplying)
        .onHover { isHovered = $0 }
        .task(id: candidate.id) {
            loadedImage = nil
            loadFailed = false
            switch candidate.source {
            case let .localFile(path):
                let img = await LocalImageCache.shared.loadThumbnail(atPath: path, maxPixelSize: 480)
                guard !Task.isCancelled else { return }
                loadedImage = img
                loadFailed = (img == nil)
            case let .embeddedData(data, _):
                let img = await LocalImageCache.shared.decodeDownsampledThumbnail(
                    from: data,
                    cacheKey: "embedded|\(candidate.id)",
                    maxPixelSize: 480
                )
                guard !Task.isCancelled else { return }
                loadedImage = img
                loadFailed = (img == nil)
            case let .remoteURL(url):
                let target = candidate.previewURL ?? url
                let img = await appState.loadRemotePreviewImage(from: target, maxPixelSize: 480)
                guard !Task.isCancelled else { return }
                loadedImage = img
                loadFailed = (img == nil)
            }
        }
    }

    @ViewBuilder
    private var thumbnailContent: some View {
        if let loadedImage {
            Image(nsImage: loadedImage)
                .resizable()
                .interpolation(.high)
                // Fit covers/logos/icons inside the preview frame so users see the entire uncropped candidate;
                // heroes fill cleanly within their wide 2-up landscape frame.
                .aspectRatio(contentMode: slot == .hero ? .fill : .fit)
                .padding(slot == .logo ? 8 : (slot == .hero ? 0 : 2))
        } else if loadFailed {
            Image(systemName: "photo")
                .foregroundStyle(.secondary)
        } else {
            ProgressView().controlSize(.small)
        }
    }
}
