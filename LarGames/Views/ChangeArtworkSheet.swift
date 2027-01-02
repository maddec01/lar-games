import AppKit
import LarGamesCore
import SwiftUI
import UniformTypeIdentifiers

/// Chooses a game's cover, backdrop, logo and icon: from what the artwork sources have, or an image of the user's own.
struct ChangeArtworkSheet: View {
    @Bindable var appState: AppState
    let gameID: String
    let fallbackGame: LibraryGame
    var initialSlot: ArtworkSlot = .cover
    var previewCandidates: [ArtworkCandidate]? = nil
    var initialStatusBanner: String? = nil
    var initialErrorBanner: String? = nil

    @Environment(\.dismiss) private var dismiss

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

    private var visibleCandidatesForSelectedSlot: [ArtworkCandidate] {
        candidates.filter { $0.slot == selectedSlot }
    }

    private var isBusyMutating: Bool {
        isApplying || appState.isScrapingArtwork
    }

    var body: some View {
        LarSheet("Artwork", subtitle: currentGame.game.title) {
            LarPlatformTile(system: currentGame.game.platformSystem, size: 44)
        } content: {
            VStack(alignment: .leading, spacing: LarSpacing.control) {
                Picker("Artwork Type", selection: $selectedSlot) {
                    ForEach(ArtworkSlot.allCases) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if let message = errorBanner ?? statusBanner {
                    LarNotice(errorBanner == nil ? .success : .warning, message) {
                        Button("Dismiss") {
                            errorBanner = nil
                            statusBanner = nil
                        }
                    }
                }
                currentArtwork
                candidatesSection
            }
            .padding(.horizontal, LarSpacing.spacious)
            .padding(.bottom, LarSpacing.control)
        } footer: {
            Button(appState.isScrapingArtwork ? "Finding Artwork…" : "Find All Artwork Again") {
                Task { await performScrapeAll() }
            }
            .disabled(isBusyMutating)
            .help("Looks for a new cover, backdrop, logo and icon. Artwork you chose yourself is kept.")
            Spacer()
            if isBusyMutating { ProgressView().controlSize(.small) }
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
                .tint(LarTheme.brandFill)
                .keyboardShortcut(.defaultAction)
        }
        .frame(width: 740, height: 680)
        .task(id: "\(selectedSlot.rawValue)|\(currentLocalPath ?? "none")|\(currentRecord?.updatedAt.timeIntervalSince1970 ?? 0)") {
            await loadCurrentSlotPreview()
        }
        .task(id: "\(selectedSlot.rawValue)|\(refreshNonce)") {
            await loadCandidates(for: selectedSlot)
        }
    }

    // MARK: - Current

    /// The art in use, which is also where an image is dropped to replace it.
    private var currentArtwork: some View {
        HStack(spacing: LarSpacing.control) {
            currentPreview
            VStack(alignment: .leading, spacing: LarSpacing.compact) {
                HStack(spacing: LarSpacing.related) {
                    Text("Current \(selectedSlot.displayName)").font(.headline)
                    if currentRecord?.isUserOverride == true { LarTag("Yours", tint: LarColor.accent) }
                }
                Text(verbatim: currentFacts).foregroundStyle(.secondary).monospacedDigit()
                Text("Drop an image here to use your own.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if currentRecord != nil {
                Button("Use Automatic") {
                    let slot = selectedSlot
                    Task { await performResetSlot(slot) }
                }
                .disabled(isBusyMutating)
            }
            Button("Choose Image…") { chooseLocalImage(for: selectedSlot) }.disabled(isBusyMutating)
        }
        .frame(height: 100)
        .larCard(padding: LarSpacing.standard, isSelected: isDropTargeted)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard !isBusyMutating else { return false }
            return handleDrop(providers: providers, for: selectedSlot)
        }
    }

    private var currentFacts: String {
        guard let record = currentRecord else { return "None yet" }
        let source = ArtworkProviderID(rawValue: record.providerID)?.displayName ?? record.providerID
        guard let width = record.width, let height = record.height, width > 0, height > 0 else { return source }
        return "\(source) · \(width) × \(height)"
    }

    private var currentPreview: some View {
        let size: CGSize = switch selectedSlot {
        case .cover: CGSize(width: 72, height: 100)
        case .hero: CGSize(width: 176, height: 84)
        case .logo: CGSize(width: 144, height: 100)
        case .icon: CGSize(width: 92, height: 92)
        }
        return LarColor.track
            .frame(width: size.width, height: size.height)
            .overlay {
                if let currentSlotImage {
                    Image(nsImage: currentSlotImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .padding(selectedSlot == .logo ? LarSpacing.related : 0)
                } else {
                    PlatformGlyphView(system: currentGame.game.platformSystem, size: 28).foregroundStyle(.secondary)
                }
            }
            .clipShape(.rect(cornerRadius: LarMetrics.smallCornerRadius, style: .continuous))
            .accessibilityHidden(true)
    }

    // MARK: - Candidates

    private var candidatesSection: some View {
        let candidates = visibleCandidatesForSelectedSlot
        return VStack(alignment: .leading, spacing: LarSpacing.standard) {
            LarSectionHeader("Found Online") {
                if isLoadingCandidates { ProgressView().controlSize(.small) }
                Button("Search Again", systemImage: "arrow.clockwise") { refreshNonce += 1 }
                    .labelStyle(.iconOnly)
                    .disabled(isLoadingCandidates || isApplying)
                    .help("Search Again")
            }
            if !providerErrors.isEmpty {
                let names = providerErrors.keys.map(\.displayName).sorted().formatted(.list(type: .and))
                Text("\(names) didn’t answer.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help(
                        providerErrors.map { "\($0.key.displayName): \($0.value)" }.sorted().joined(separator: "\n")
                    )
            }
            Group {
                if isLoadingCandidates && candidates.isEmpty {
                    ProgressView("Searching…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if candidates.isEmpty {
                    ContentUnavailableView(
                        "Nothing Found", systemImage: "photo.on.rectangle.angled",
                        description: Text("Choose an image of your own, or turn on more sources in Settings.")
                    )
                } else {
                    ScrollView {
                        LazyVGrid(columns: candidateColumns(for: selectedSlot), spacing: LarSpacing.standard) {
                            ForEach(candidates) { candidate in
                                CandidateThumbnailCard(
                                    appState: appState, candidate: candidate, slot: candidate.slot,
                                    isCurrent: isCandidateCurrentlyApplied(candidate), isApplying: isBusyMutating
                                ) {
                                    Task { await performApplyCandidate(candidate) }
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func candidateColumns(for slot: ArtworkSlot) -> [GridItem] {
        switch slot {
        case .hero, .logo:
            return [
                GridItem(.flexible(), spacing: LarSpacing.standard),
                GridItem(.flexible(), spacing: LarSpacing.standard),
            ]
        case .cover, .icon:
            return [GridItem(.adaptive(minimum: 146, maximum: 184), spacing: LarSpacing.standard)]
        }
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
                : "Your custom artwork was kept (\(summary.skippedUserOverrides.map(\.displayName).joined(separator: ", ")))."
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
                guard !isBusyMutating else { return }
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
            statusBanner = "Applied custom \(targetSlot.displayName.lowercased())."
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

    @State private var loadedImage: NSImage?
    @State private var loadFailed = false

    private var previewHeight: CGFloat {
        switch slot {
        case .cover: return 196
        case .hero: return 108
        case .logo: return 94
        case .icon: return 118
        }
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: LarSpacing.related) {
                // An overlay, so wide art never pushes past its column.
                LarColor.track
                    .frame(maxWidth: .infinity)
                    .frame(height: previewHeight)
                    .overlay { thumbnailContent }
                    .clipShape(.rect(cornerRadius: LarMetrics.smallCornerRadius, style: .continuous))
                    .overlay {
                        if isCurrent {
                            RoundedRectangle(cornerRadius: LarMetrics.smallCornerRadius, style: .continuous)
                                .strokeBorder(LarColor.accent, lineWidth: 2)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if isCurrent {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.white, LarColor.accent)
                                .padding(LarSpacing.related)
                        }
                    }
                VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                    Text(candidate.providerID.displayName).font(.callout.weight(.medium))
                    Text(verbatim: facts).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                .lineLimit(1)
            }
        }
        .buttonStyle(LarCardButtonStyle(padding: LarSpacing.related))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .disabled(isApplying)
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

    private var facts: String {
        guard let width = candidate.width, let height = candidate.height, width > 0, height > 0 else {
            return candidate.label
        }
        return "\(candidate.label) · \(width) × \(height)"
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
