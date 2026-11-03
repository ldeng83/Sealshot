import AppKit
import SwiftUI

/// "Send Feedback…" window: Title + Description, Cancel / Submit. Submit files
/// an issue in the public GitHub repo through the feedback relay
/// (`FeedbackIssue`), so anyone can send feedback without an email client or a
/// GitHub account; the confirmation shows the new issue's link. If sending
/// fails, "Email Instead" hands the text to the email flow (`FeedbackComposer`).
///
/// A plain modeless window, never `NSApp.runModal(for:)`: the callers are
/// SwiftUI buttons, and a nested modal loop started from them hangs the app
/// (see the note in `FeedbackComposer.present`).
@MainActor
enum FeedbackFormWindow {

    /// The open window, if any; reused so a second click just brings it forward.
    private static var window: NSWindow?

    /// First-open size; afterwards the user's own size is remembered.
    private static let defaultContentSize = NSSize(width: 480, height: 400)

    static func present() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = FeedbackFormView(
            onClose: { close() },
            onEmailInstead: { prefill in
                close()
                // Next run-loop turn, so this window is gone before the email
                // flow looks for a window to attach its sheet to.
                DispatchQueue.main.async { FeedbackComposer.present(prefill: prefill) }
            })
        let host = NSHostingController(rootView: view)
        // Only the SwiftUI minimum constrains the window, so it can grow
        // freely but never shrink past the point where the form clips.
        host.sizingOptions = [.minSize]
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .resizable]
        window.title = "Send Feedback"
        window.isReleasedWhenClosed = false
        window.setContentSize(defaultContentSize)
        window.center()
        // Restores the last size and position, if any (after center(), so a
        // saved frame wins over the default).
        window.setFrameAutosaveName("SealshotFeedbackWindow")
        self.window = window
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { _ in
            MainActor.assumeIsolated { Self.window = nil }
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private static func close() {
        window?.close()   // willClose clears `window`
    }
}

private struct FeedbackFormView: View {
    var onClose: () -> Void
    var onEmailInstead: (_ prefill: String) -> Void

    private enum Phase: Equatable {
        case editing
        case sending
        case failed(FeedbackIssue.SubmitError)
        case sent(URL?)
    }

    private static let descriptionPlaceholder = """
        What happened, and what did you expect instead?
        For a bug, the steps to reproduce it help a lot.
        """

    @State private var title = ""
    @State private var details = ""
    @State private var phase: Phase = .editing
    @FocusState private var titleFocused: Bool

    var body: some View {
        Group {
            if case .sent(let issueURL) = phase { thanks(issueURL) } else { form }
        }
        .padding(20)
        .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Title").font(.headline)
                TextField("A short summary", text: $title)
                    .textFieldStyle(.roundedBorder)
                    .focused($titleFocused)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Description").font(.headline)
                TextEditor(text: $details)
                    .font(.body)
                    // Takes up whatever height the window is resized to.
                    .frame(minHeight: 120, maxHeight: .infinity)
                    .scrollContentBackground(.hidden)
                    // TextEditor has no placeholder of its own on macOS 14.
                    // Inset 5pt to line up with the editor's text (its line
                    // fragment padding); hit-testing off so clicks reach it.
                    .overlay(alignment: .topLeading) {
                        if details.isEmpty {
                            Text(Self.descriptionPlaceholder)
                                .font(.body)
                                .foregroundStyle(.tertiary)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(4)
                    .background(Color(nsColor: .textBackgroundColor))
                    .overlay(RoundedRectangle(cornerRadius: 5)
                        .stroke(Color(nsColor: .separatorColor)))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            if case .failed(let error) = phase {
                Label(error.message, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                if case .failed = phase {
                    Button("Email Instead") { onEmailInstead(prefill) }
                }
                Spacer()
                if phase == .sending { ProgressView().controlSize(.small) }
                Button("Cancel", action: onClose)
                    .keyboardShortcut(.cancelAction)
                Button("Submit", action: submit)
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(phase == .sending
                              || !FeedbackIssue.canSubmit(title: title, description: details))
                    .help("Submit (⌘↩)")
            }
            .padding(.top, 4)
        }
        .disabled(phase == .sending)
        .onAppear { titleFocused = true }
    }

    private func thanks(_ issueURL: URL?) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 40))
                .foregroundStyle(.green)
            Text("Thanks for your feedback!").font(.headline)
            if let issueURL {
                Text("It's posted as a GitHub issue. Open it to follow progress or add screenshots and details in a comment.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Link(issueURL.absoluteString, destination: issueURL)
                    .font(.callout)
                    .textSelection(.enabled)
                HStack(spacing: 10) {
                    Button("Done", action: onClose)
                        .keyboardShortcut(.cancelAction)
                    Button("View Issue") {
                        NSWorkspace.shared.open(issueURL)
                        onClose()
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                }
                .controlSize(.large)
                .padding(.top, 6)
            } else {
                Text("It was sent to the Sealshot team.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Done", action: onClose)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The typed text, carried into the email draft if sending fails.
    private var prefill: String {
        let t = FeedbackIssue.trimmedTitle(title)
        let d = details.trimmingCharacters(in: .whitespacesAndNewlines)
        return [t, d].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private func submit() {
        guard FeedbackIssue.canSubmit(title: title, description: details) else { return }
        phase = .sending
        let payload = FeedbackIssue.payload(title: title, description: details)
        Task {
            switch await FeedbackIssue.submit(payload) {
            case .success(let issueURL): phase = .sent(issueURL)
            case .failure(let error): phase = .failed(error)
            }
        }
    }
}
