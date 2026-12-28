#if os(iOS)
import GitHubKit
import HermesUI
import SwiftUI

/// What the app shows while nobody is signed in: the button that starts a sign-in, and the
/// app's one setting. This screen is the app's first-run setup.
public struct SignedOutView: View {
    private let model: AccountsModel
    @AppStorage(ArchiveSettings.allowsCellularKey) private var allowsCellular = false
    /// The maximum width of the setting's row, so the row doesn't span an iPad's screen.
    private static let settingWidth: CGFloat = 420

    public init(model: AccountsModel) {
        self.model = model
    }

    public var body: some View {
        ContentUnavailableView {
            Label("Hermes", systemImage: "arrow.triangle.pull")
        } description: {
            Text("Sign in to GitHub to review pull requests.")
        } actions: {
            Button("Sign In with GitHub") { model.startSignIn() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
        .safeAreaInset(edge: .bottom) {
            Toggle(isOn: $allowsCellular) {
                Text("Download Repositories on Cellular")
                Text("Go to Definition downloads a pull request's repository and searches it. On cellular data, it searches only the diff unless this is on.")
            }
            .frame(maxWidth: Self.settingWidth)
            .padding()
        }
    }
}

extension View {
    /// Presents the sign-in sheet while a sign-in is in progress. Dismissing the
    /// sheet cancels the sign-in.
    public func signInSheet(_ model: AccountsModel) -> some View {
        sheet(isPresented: Binding(get: { model.attempt != nil }, set: { if !$0 { model.cancelSignIn() } })) {
            SignInView(model: model)
        }
    }
}

/// The steps of a device sign-in: the code to enter on GitHub, the wait for the
/// user's approval, and the reason when it fails.
struct SignInView: View {
    let model: AccountsModel

    var body: some View {
        NavigationStack {
            Group {
                switch model.attempt {
                // `attempt` is nil between the end of the sign-in and the dismissal of the sheet.
                case .requestingCode, nil:
                    ProgressView("Asking GitHub for a code…")
                case .waiting(let code):
                    DeviceCodeView(code: code)
                case .loadingProfile:
                    ProgressView("Loading your profile…")
                case .failed(let message):
                    ContentUnavailableView {
                        Label("Couldn't Sign In", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Try Again") { model.startSignIn() }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .navigationTitle("Sign In to GitHub")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.cancelSignIn() }
                }
            }
        }
    }
}

private struct DeviceCodeView: View {
    let code: DeviceCode
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: Theme.readingSectionSpacing) {
            VStack(spacing: Theme.readingHeadingSpacing) {
                Text("Enter this code on GitHub")
                    .font(Theme.Fonts.paneHeading)
                Text(code.userCode)
                    .font(Theme.Fonts.signInCode)
                    .textSelection(.enabled)
                    .speechSpellsOutCharacters()
            }

            Button {
                UIPasteboard.general.string = code.userCode
                openURL(code.verificationURL)
            } label: {
                Label("Copy Code and Open GitHub", systemImage: "arrow.up.forward.app")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            VStack(spacing: Theme.readingHeadingSpacing) {
                HStack(spacing: Theme.rowGlyphSpacing) {
                    ProgressView()
                    Text("Waiting for you to approve the sign-in on GitHub")
                }
                Text("The code expires at \(code.expiresAt, style: .time).")
            }
            .font(Theme.Fonts.meta)
            .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(Theme.readingHorizontalInset)
    }
}
#endif
