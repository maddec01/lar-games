import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import LarGamesCore
import SwiftUI

/// Renders any URL string into a crisp, high-contrast, dark-on-white `NSImage` QR code
/// with a generous white quiet zone for instant scanning by the Steam Mobile App.
enum CoreImageQRRenderer {
    static func render(text: String, pixelSize: Int = 260) -> NSImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }

        let extent = output.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }
        let scale = max(4.0, floor(Double(pixelSize) / Double(max(extent.width, extent.height))))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgQR = context.createCGImage(scaled, from: scaled.extent) else { return nil }

        let quiet = Int(scale * 3)
        let totalW = cgQR.width + quiet * 2
        let totalH = cgQR.height + quiet * 2
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: totalW,
            height: totalH,
            bitsPerComponent: 8,
            bytesPerRow: totalW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.interpolationQuality = .none
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))
        ctx.draw(cgQR, in: CGRect(x: quiet, y: quiet, width: cgQR.width, height: cgQR.height))

        guard let finalCG = ctx.makeImage() else { return nil }
        return NSImage(cgImage: finalCG, size: NSSize(width: totalW, height: totalH))
    }
}

/// Native 1-step Steam QR Code Sign-In sheet powered by Valve's official `IAuthenticationService`.
/// Scan with the Steam Mobile App to automatically sync your owned Steam library, playtimes, and achievements —
/// zero Steam Web API key hunting and zero `config.vdf` mutations.
struct SteamQRSignInSheet: View {
    @Bindable var appState: AppState
    let onDismiss: () -> Void

    @State private var challenge: SteamQRChallenge?
    @State private var qrImage: NSImage?
    @State private var statusText: String = "Getting a code from Steam…"
    @State private var errorMessage: String?
    @State private var isLoading = true
    @State private var isSignedIn = false
    @State private var signedInAccountName: String?
    @State private var showingAdvancedAPIKey = false
    @State private var manualSteamID: String = ""
    @State private var manualAPIKey: String = ""
    @State private var pollTask: Task<Void, Never>?

    var body: some View {
        LarSheet(
            "Sign In to Steam", subtitle: "Brings in the games you own with their playtime and achievements."
        ) {
            LarIconTile(systemImage: "qrcode", size: 44)
        } content: {
            VStack(alignment: .leading, spacing: LarSpacing.control) {
                if isSignedIn {
                    LarNotice(
                        .success, "Signed in as \(signedInAccountName ?? "your Steam account")",
                        message: "Your games, playtime and achievements are syncing. The sign-in is kept encrypted on this Mac."
                    )
                } else {
                    qrSignInContent
                }
                DisclosureGroup("Use a Web API Key Instead", isExpanded: $showingAdvancedAPIKey) {
                    advancedAPIKeyForm.padding(.top, LarSpacing.standard)
                }
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, LarSpacing.spacious)
            .padding(.bottom, LarSpacing.spacious)
            .frame(maxHeight: .infinity, alignment: .top)
        } footer: {
            if !isSignedIn {
                Button("New Code") { restartQRSession() }.disabled(isLoading)
            }
            Spacer()
            if isSignedIn {
                Button("Done", action: close)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .tint(LarTheme.brandFill)
            } else {
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
            }
        }
        .frame(width: 560, height: showingAdvancedAPIKey ? 550 : 430)
        .onAppear {
            manualSteamID = appState.steamID64.isEmpty
                ? (appState.localSteamUserHints.first?.steamID64 ?? "")
                : appState.steamID64
            restartQRSession()
        }
        .onDisappear {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    private func close() {
        pollTask?.cancel()
        onDismiss()
    }

    private var qrSignInContent: some View {
        HStack(spacing: LarSpacing.spacious) {
            ZStack {
                // White in every appearance, as a phone needs the contrast to read the code.
                RoundedRectangle(cornerRadius: LarMetrics.controlCornerRadius, style: .continuous).fill(.white)
                if let qrImage {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .aspectRatio(1, contentMode: .fit)
                        .padding(LarSpacing.related)
                        .accessibilityLabel("Steam sign-in code")
                } else if isLoading {
                    ProgressView().environment(\.colorScheme, .light)
                } else {
                    Label("Expired", systemImage: "qrcode").foregroundStyle(.black.opacity(0.6))
                }
            }
            .frame(width: 196, height: 196)

            VStack(alignment: .leading, spacing: LarSpacing.standard) {
                stepLine("1", "Open the **Steam** app on your phone")
                stepLine("2", "Tap **Steam Guard**")
                stepLine("3", "Scan this code and tap **Sign In**")
                HStack(spacing: LarSpacing.related) {
                    if errorMessage == nil && !isLoading { ProgressView().controlSize(.mini) }
                    Text(errorMessage ?? statusText)
                        .font(.caption)
                        .foregroundStyle(errorMessage != nil ? LarColor.warning : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let localHint = appState.localSteamUserHints.first {
                    Text("Steam on this Mac is signed in as **\(localHint.personaName)**.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .larCard()
    }

    private func stepLine(_ number: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LarSpacing.related) {
            Text(number)
                .font(.caption.weight(.bold))
                .foregroundStyle(LarColor.accent)
                .frame(width: 20, height: 20)
                .background(LarColor.accent.opacity(0.14), in: .circle)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var advancedAPIKeyForm: some View {
        VStack(alignment: .leading, spacing: LarSpacing.related) {
            TextField("SteamID64", text: $manualSteamID).autocorrectionDisabled(true)
            SecureField("Web API Key", text: $manualAPIKey)
            HStack {
                Button("Get a Key from Steam…") {
                    if let url = URL(string: "https://steamcommunity.com/dev/apikey") { NSWorkspace.shared.open(url) }
                }
                .buttonStyle(.link)
                Spacer()
                Button("Save and Sync") { saveManualAPIKey() }
                    .disabled(
                        manualSteamID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || manualAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
            }
        }
        .textFieldStyle(.roundedBorder)
    }

    private func saveManualAPIKey() {
        let trimmedID = manualSteamID.trimmingCharacters(in: .whitespacesAndNewlines)
        if let err = appState.completeSteamAPIKeyLogin(steamID64: trimmedID, apiKey: manualAPIKey) {
            errorMessage = err
            return
        }
        pollTask?.cancel()
        signedInAccountName = appState.localSteamUserHints.first(where: { $0.steamID64 == trimmedID })?.personaName ?? trimmedID
        isSignedIn = true
    }

    private func restartQRSession() {
        pollTask?.cancel()
        isLoading = true
        errorMessage = nil
        qrImage = nil
        statusText = "Getting a code from Steam…"

        pollTask = Task { @MainActor in
            do {
                var currentChallenge = try await appState.beginSteamQRLogin()
                guard !Task.isCancelled else { return }
                self.challenge = currentChallenge
                self.qrImage = CoreImageQRRenderer.render(text: currentChallenge.challengeURL)
                self.isLoading = false
                self.statusText = "Waiting for confirmation on your phone…"

                // Poll ONLY while this sheet is open — cancelled immediately on dismiss or completion (zero idle polling!).
                var consecutivePollErrors = 0
                var autoRenewalsRemaining = 5
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(currentChallenge.pollIntervalSeconds))
                    guard !Task.isCancelled else { return }

                    let outcome: SteamQRPollOutcome
                    do {
                        outcome = try await appState.pollSteamQRLogin(challenge: currentChallenge)
                        consecutivePollErrors = 0
                    } catch is CancellationError {
                        return
                    } catch {
                        consecutivePollErrors += 1
                        if consecutivePollErrors >= 3 {
                            throw error
                        }
                        self.statusText = "Reconnecting to Steam…"
                        continue
                    }
                    guard !Task.isCancelled else { return }

                    switch outcome {
                    case let .pending(updated):
                        self.statusText = "Waiting for confirmation on your phone…"
                        if let updated {
                            currentChallenge = updated
                            self.challenge = updated
                            self.qrImage = CoreImageQRRenderer.render(text: updated.challengeURL)
                        }
                    case let .scannedAwaitingApproval(updated):
                        self.statusText = "Code scanned. Tap Sign In on your phone to finish…"
                        if let updated {
                            currentChallenge = updated
                            self.challenge = updated
                            self.qrImage = CoreImageQRRenderer.render(text: updated.challengeURL)
                        }
                    case let .completed(tokens):
                        if let persistError = await appState.completeSteamQRLogin(tokens: tokens) {
                            self.errorMessage = persistError
                            self.statusText = "Could not save Steam session."
                            return
                        }
                        self.signedInAccountName = tokens.accountName
                        self.isSignedIn = true
                        self.statusText = "Signed in."
                        return
                    case .expired:
                        if autoRenewalsRemaining > 0 {
                            autoRenewalsRemaining -= 1
                            self.statusText = "Refreshing code…"
                            currentChallenge = try await appState.beginSteamQRLogin()
                            guard !Task.isCancelled else { return }
                            self.challenge = currentChallenge
                            self.qrImage = CoreImageQRRenderer.render(text: currentChallenge.challengeURL)
                            self.statusText = "Code refreshed — waiting for confirmation on your phone…"
                            continue
                        }
                        self.qrImage = nil
                        self.errorMessage = "Code expired. Click “New Code” to try again."
                        return
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                self.isLoading = false
                self.errorMessage = error.localizedDescription
            }
        }
    }
}
