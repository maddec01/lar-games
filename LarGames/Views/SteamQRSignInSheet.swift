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

    @Environment(\.colorScheme) private var colorScheme
    @State private var challenge: SteamQRChallenge?
    @State private var qrImage: NSImage?
    @State private var statusText: String = "Generating Steam QR code…"
    @State private var errorMessage: String?
    @State private var isLoading = true
    @State private var isSignedIn = false
    @State private var signedInAccountName: String?
    @State private var showingAdvancedAPIKey = false
    @State private var manualSteamID: String = ""
    @State private var manualAPIKey: String = ""
    @State private var pollTask: Task<Void, Never>?

    private var accent: Color {
        LarTheme.accent(for: colorScheme)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(LarTheme.brandFill.opacity(colorScheme == .dark ? 0.24 : 0.14))
                        .frame(width: 40, height: 40)
                    Image(systemName: "qrcode.viewfinder")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(accent)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sign In to Steam")
                        .font(.title3.weight(.semibold))
                    Text("Scan with the Steam Mobile App to sync your library, playtime, and achievements.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(20)

            Divider()

            VStack(alignment: .leading, spacing: 18) {
                if isSignedIn {
                    signedInSuccessView
                } else {
                    qrSignInContent
                }

                DisclosureGroup("Advanced: Sign In with Steam Web API Key", isExpanded: $showingAdvancedAPIKey) {
                    advancedAPIKeyForm
                        .padding(.top, 10)
                }
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
            }
            .padding(20)

            Spacer(minLength: 0)
            Divider()

            HStack {
                if !isSignedIn {
                    Button("New QR Code") {
                        restartQRSession()
                    }
                    .buttonStyle(.bordered)
                    .disabled(isLoading)
                }
                Spacer()
                Button(isSignedIn ? "Done" : "Cancel") {
                    pollTask?.cancel()
                    onDismiss()
                }
                .keyboardShortcut(isSignedIn ? .defaultAction : .cancelAction)
                .buttonStyle(.borderedProminent)
                .tint(isSignedIn ? LarTheme.brandFill : Color.secondary.opacity(0.35))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 560, height: showingAdvancedAPIKey ? 580 : 472)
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

    private var qrSignInContent: some View {
        HStack(alignment: .center, spacing: 22) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 196, height: 196)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 3)

                if let qrImage {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .aspectRatio(1, contentMode: .fit)
                        .frame(width: 182, height: 182)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else if isLoading {
                    ProgressView()
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "qrcode")
                            .font(.system(size: 36))
                            .foregroundStyle(.secondary)
                        Text("Expired")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Scan with Steam Mobile App")
                    .font(.headline)

                VStack(alignment: .leading, spacing: 6) {
                    stepLine("1", "Open the **Steam** app on your phone")
                    stepLine("2", "Tap the **Steam Guard** shield tab")
                    stepLine("3", "Scan this QR code and tap **Sign In**")
                }

                HStack(spacing: 6) {
                    if errorMessage == nil && !isLoading {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Text(errorMessage ?? statusText)
                        .font(.caption)
                        .foregroundStyle(errorMessage != nil ? .orange : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)

                if let localHint = appState.localSteamUserHints.first {
                    Text("Local Steam detected: **\(localHint.personaName)**")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.85))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func stepLine(_ num: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(num)
                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Circle().fill(LarTheme.brandFill))
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var signedInSuccessView: some View {
        HStack(spacing: 16) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 40))
                .foregroundStyle(colorScheme == .dark ? Color(red: 0.42, green: 0.88, blue: 0.56) : Color(red: 0.06, green: 0.44, blue: 0.18))
            VStack(alignment: .leading, spacing: 4) {
                Text("Signed In as \(signedInAccountName ?? "Steam User")")
                    .font(.headline)
                Text("Your Steam session is saved encrypted locally on this Mac. Games, playtime, and achievements are syncing in the background.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.green.opacity(colorScheme == .dark ? 0.14 : 0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.green.opacity(0.28), lineWidth: 1)
        )
    }

    private var advancedAPIKeyForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("SteamID64 (e.g. 76561198012345678)", text: $manualSteamID)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled(true)
            SecureField("Steam Web API Key (steamcommunity.com/dev/apikey)", text: $manualAPIKey)
                .textFieldStyle(.roundedBorder)
            HStack {
                Button("Open Steam API Key Page…") {
                    if let url = URL(string: "https://steamcommunity.com/dev/apikey") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.link)
                .font(.caption)
                Spacer()
                Button("Save Key & Sync") {
                    saveManualAPIKey()
                }
                .buttonStyle(.borderedProminent)
                .tint(LarTheme.brandFill)
                .controlSize(.small)
                .disabled(
                    manualSteamID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || manualAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
        }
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
        statusText = "Generating Steam QR code…"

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
                        self.statusText = "QR code scanned. Tap Sign In on your phone to finish…"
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
                            self.statusText = "Refreshing QR code…"
                            currentChallenge = try await appState.beginSteamQRLogin()
                            guard !Task.isCancelled else { return }
                            self.challenge = currentChallenge
                            self.qrImage = CoreImageQRRenderer.render(text: currentChallenge.challengeURL)
                            self.statusText = "QR code refreshed — waiting for confirmation on your phone…"
                            continue
                        }
                        self.qrImage = nil
                        self.errorMessage = "QR code expired. Click “New QR Code” to try again."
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
