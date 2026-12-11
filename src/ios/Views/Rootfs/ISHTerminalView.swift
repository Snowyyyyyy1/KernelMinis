//
//  ISHTerminalView.swift
//  MinisApp
//
//  Terminal view for Linux shell interaction
//

import SwiftUI
import UIKit

struct ISHTerminalView: View {
    var sessionId: String? = nil
    var showCloseButton: Bool = false
    var initCommand: String? = nil

    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel = ISHTerminalViewModel()
    @State private var showFileBrowser = false
    @State private var showRootfsManagement = false
    @State private var ctrlActive = false
    @State private var keyboardActive = true
    /// Whether the software keyboard is currently visible (separate from first
    /// responder state). On Mac Catalyst or iPad with external keyboard, the
    /// software keyboard can be hidden while the input view remains first
    /// responder and continues to receive hardware key events.
    @State private var softwareKeyboardVisible = false
    /// URL captured from an OSC `MinisOpenURL` marker emitted by
    /// /usr/local/bin/minis-open — presented in an in-app WKWebView sheet.
    @State private var linkPreviewURL: URL?
    /// Track whether a sheet is presented so we can resign first responder
    /// and stop fighting with text fields inside the sheet.
    private var isSheetPresented: Bool { showFileBrowser || showRootfsManagement }

    var body: some View {
        ZStack {
            TerminalCanvasView(
                emulator: viewModel.emulator,
                onResize: { cols, rows in
                    viewModel.handleResize(cols: cols, rows: rows)
                },
                onPaste: { data in
                    viewModel.sendInput(data)
                },
                onTap: {
                    // Toggle the keyboard. Mirrors TerminalKeyboardAccessory's
                    // Show/Hide button: if visible, hide; if hidden but input
                    // view is still first responder (external keyboard / user
                    // swiped it away), toggle off-then-on to force a fresh
                    // becomeFirstResponder cycle; otherwise just activate.
                    if softwareKeyboardVisible {
                        keyboardActive = false
                    } else if keyboardActive {
                        keyboardActive = false
                        DispatchQueue.main.async { keyboardActive = true }
                    } else {
                        keyboardActive = true
                    }
                },
                onDoubleTap: {
                    viewModel.sendInput(Data([0x09]))
                }
            )

            // Invisible keyboard input capture
            TerminalInputView(
                onInput: { data in viewModel.sendInput(data) },
                applicationCursorKeys: viewModel.emulator.applicationCursorKeys,
                isActive: $keyboardActive,
                ctrlActive: $ctrlActive,
                isTerminalVisible: !isSheetPresented
            )
            .frame(width: 1, height: 1)
            .opacity(0)
        }
        // Terminal fills the full screen — keyboard floats on top.
        // This prevents bounds changes from triggering terminal resize (SIGWINCH).
        .ignoresSafeArea(.keyboard)
        // Accessory bar is pinned above the keyboard via safeAreaInset.
        // It moves with the keyboard but does NOT affect the terminal's frame.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            TerminalKeyboardAccessory(
                onInput: { data in viewModel.sendInput(data) },
                ctrlActive: $ctrlActive,
                onShowFileBrowser: { showFileBrowser = true },
                onShowRootfsManagement: { showRootfsManagement = true },
                keyboardActive: $keyboardActive,
                softwareKeyboardVisible: softwareKeyboardVisible,
                onPaste: {
                    guard let text = UIPasteboard.general.string, !text.isEmpty,
                          let data = text.data(using: .utf8) else { return }
                    viewModel.sendInput(data)
                }
            )
        }
        .background(Color.black)
        .navigationTitle("Minis Shell")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showCloseButton {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                    }
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    viewModel.clearScreen()
                } label: {
                    Image(systemName: "paintbrush")
                }
            }
        }
        .onAppear {
            viewModel.startShell(sessionId: sessionId, initCommand: initCommand)
            // Claim the broker so AIChatView (which sits beneath our
            // fullScreenCover) stops presenting web URLs on top — otherwise
            // its .sheet(item: $safariURL) tries to present while the
            // fullScreenCover is up, SwiftUI dismisses the terminal to make
            // room for the sheet, and the user sees "terminal closes,
            // browser opens, loading forever". Cleared in .onDisappear.
            MinisOpenURLBroker.shared.terminalVisible = true
        }
        .onDisappear {
            MinisOpenURLBroker.shared.terminalVisible = false
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
            let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            TerminalRedrawLog.log("keyboardWillShow endFrame=\(end) active=\(keyboardActive)")
            softwareKeyboardVisible = true
            if !isSheetPresented {
                keyboardActive = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            TerminalRedrawLog.log("keyboardWillHide active=\(keyboardActive)")
            softwareKeyboardVisible = false
            // Do NOT set keyboardActive = false here. On Mac Catalyst and
            // iPad with external keyboard, the software keyboard is hidden
            // but the TerminalKeyInputView must remain first responder to
            // receive hardware key events. Resigning first responder here
            // would break all keyboard input for interactive programs like
            // `gh auth login`, `read`, vim, etc.
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if !isSheetPresented {
                keyboardActive = true
            }
        }
        .sheet(isPresented: $showFileBrowser) {
            NavigationStack {
                FileBrowserView()
            }
        }
        .sheet(isPresented: $showRootfsManagement) {
            NavigationStack {
                RootfsManagementView()
            }
        }
        // In-app WKWebView preview for URLs emitted by `minis-open` via
        // the OSC 1337 MinisOpenURL marker. `TerminalEmulator` parses the
        // marker and forwards the URL through `MinisOpenURLBroker`.
        // `.dropFirst()` skips the broker's current value on first attach
        // so a stale URL from an earlier session isn't re-presented.
        .onReceive(MinisOpenURLBroker.shared.$pendingURL.dropFirst().compactMap { $0 }) { url in
            // Only web schemes are routed here — minis:// resource
            // previews need AIChatView's `handleMinisURLTap` and aren't
            // reachable from the standalone terminal. Consume either way
            // so the broker doesn't leak a stale pendingURL back to chat
            // on next attach.
            if MinisOpenURLBroker.isWebScheme(url.scheme),
               linkPreviewURL?.absoluteString != url.absoluteString {
                linkPreviewURL = url
            }
            MinisOpenURLBroker.shared.consume()
        }
        .sheet(item: $linkPreviewURL) { url in
            // Reuse the exact same preview the AIChat markdown-link tap
            // uses — `MinisLinkPreviewView` with its toolbar (reload /
            // stop / Safari / share / expand to fullscreen). The underlying
            // `WebViewHolder` reads the user's Browser Settings UA and
            // shares the global process pool, so cookies / HSTS state /
            // user agent match the rest of the app. `browserPool: nil`
            // is fine — the preview view doesn't actually use it.
            MinisLinkPreviewView(url: url, browserPool: nil)
        }
    }
}

// MARK: - View Model

private final class Stage1TerminalOutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var pendingData = Data()

    /// Returns true when this chunk transitioned the buffer from empty to
    /// non-empty and therefore needs one main-queue drain block.
    func append(_ chunk: Data) -> Bool {
        lock.lock()
        let wasEmpty = pendingData.isEmpty
        pendingData.append(chunk)
        lock.unlock()
        return wasEmpty
    }

    func drain() -> Data {
        lock.lock()
        let drained = pendingData
        pendingData.removeAll(keepingCapacity: true)
        lock.unlock()
        return drained
    }
}

class ISHTerminalViewModel: ObservableObject {
    let emulator = TerminalEmulator()
    private let logger = AppLogger(category: "ISHTerminalViewModel")

    private var isShellStarted = false
    private let terminalStateLock = NSLock()
    private var terminalIO: Stage1ExecutionTerminalIO?
    private var outputPumpTask: Task<Void, Never>?
    private var pendingInput = Data()
    private var currentColumns = 80
    private var currentRows = 24

    init() {
        emulator.onResponse = { [weak self] data in
            self?.sendInput(data)
        }
    }

    deinit {
        outputPumpTask?.cancel()
        terminalStateLock.lock()
        let terminal = terminalIO
        terminalStateLock.unlock()
        terminal?.close()
    }

    func startShell(sessionId: String? = nil, initCommand: String? = nil) {
        guard !isShellStarted else { return }
        isShellStarted = true

        let totalStart = CFAbsoluteTimeGetCurrent()
        Task.detached { [weak self] in
            guard let self else { return }
            do {
                let driver = try Stage1ExecutionRuntimeLocator.driver()
                try await Stage1ExecutionRuntimeLocator.ensureRuntime()
                if let sid = sessionId {
                    try await driver.backend.prepareSession(sid)
                }

                // The driver owns the session-helper wrapper. This caller
                // passes the compatibility environment explicitly and never
                // writes global kernel environment state.
                let customEnv = await MainActor.run { EnvVarStore.shared.allAsDict() }
                let environment = Stage1ExecutionEnvironment.mergingCustom(customEnv)
                let size = self.terminalSizeSnapshot()
                let terminal: Stage1ExecutionTerminalIO
                if let sessionId {
                    let context = ExecutionContext(
                        sessionID: sessionId,
                        ownerID: nil,
                        workingDirectory: AIChatViewModel.minisLinuxBaseDir,
                        environment: environment
                    )
                    terminal = try await driver.openTerminal(
                        context: context,
                        columns: size.columns,
                        rows: size.rows
                    )
                } else {
                    terminal = try await driver.openSystemTerminal(
                        workingDirectory: "/root",
                        environment: environment,
                        columns: size.columns,
                        rows: size.rows
                    )
                }
                await MainActor.run {
                    self.installTerminal(terminal)
                    self.finishStartShell(
                        totalStart: totalStart,
                        sessionId: sessionId,
                        initCommand: initCommand
                    )
                }
            } catch {
                await MainActor.run {
                    self.failStartShell(error)
                }
            }
        }
    }

    private func terminalSizeSnapshot() -> (columns: Int, rows: Int) {
        terminalStateLock.lock()
        defer { terminalStateLock.unlock() }
        return (currentColumns, currentRows)
    }

    /// Install the opened terminal, start its output pump, then flush input
    /// typed while boot/open was in flight. The flush deliberately precedes
    /// the automatic cd/init-command input below, preserving user typing order.
    private func installTerminal(_ terminal: Stage1ExecutionTerminalIO) {
        terminalStateLock.lock()
        terminalIO = terminal
        let buffered = pendingInput
        pendingInput.removeAll()
        terminalStateLock.unlock()

        startOutputPump(terminal)
        let size = terminalSizeSnapshot()
        terminal.resize(size.columns, size.rows)
        if !buffered.isEmpty {
            writeToTerminal(terminal, data: buffered)
        }
    }

    private func failStartShell(_ error: Error) {
        isShellStarted = false
        let msg = "Failed to start shell: \(error.localizedDescription)\r\n"
        if let data = msg.data(using: .utf8) {
            emulator.feed(data)
        }
        logger.error("[StartShell] failed: \(error.localizedDescription)")
    }

    private func startOutputPump(_ terminal: Stage1ExecutionTerminalIO) {
        outputPumpTask?.cancel()
        let emulator = self.emulator
        let buffer = Stage1TerminalOutputBuffer()
        outputPumpTask = Task.detached {
            for await chunk in terminal.output {
                guard buffer.append(chunk) else { continue }
                DispatchQueue.main.async {
                    let drained = buffer.drain()
                    guard !drained.isEmpty else { return }
                    emulator.feed(drained)
                }
            }
        }
    }

    /// The half of startup that runs after `openTerminal` returns. There is
    /// no global kernel output callback or environment slot in the Swipterm
    /// path; the terminal instance is already session-scoped by this point.
    private func finishStartShell(totalStart: CFAbsoluteTime,
                                  sessionId: String?,
                                  initCommand: String?) {
        logger.info("[StartShell] TOTAL: \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - totalStart) * 1000))ms (sessionId=\(sessionId ?? "nil"))")

        // If opened from a session, cd to the session's shared directory
        if sessionId != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                if let data = "cd /var/minis && clear\n".data(using: .utf8) {
                    self?.sendInput(data)
                }
                // Pre-fill init command (without newline) so the user can review before pressing Enter
                if let cmd = initCommand, !cmd.isEmpty {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        if let data = cmd.data(using: .utf8) {
                            self?.sendInput(data)
                        }
                    }
                }
            }
        } else if let cmd = initCommand, !cmd.isEmpty {
            // Pre-fill init command (without newline) after shell starts
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                if let data = cmd.data(using: .utf8) {
                    self?.sendInput(data)
                }
            }
        }
    }

    /// Serial queue for terminal writes. The facade write is async, so each
    /// block waits for completion here rather than letting concurrent Tasks
    /// reorder user input. Blocking this private queue mirrors the old tty
    /// input backpressure boundary without touching the main thread.
    private let inputQueue = DispatchQueue(label: "com.openminis.terminal.input")

    func sendInput(_ data: Data) {
        let tEnq = TerminalRedrawLog.nowMs()
        let size = data.count
        terminalStateLock.lock()
        let terminal = terminalIO
        if terminal == nil && isShellStarted {
            pendingInput.append(data)
        }
        terminalStateLock.unlock()
        guard let terminal else { return }
        writeToTerminal(terminal, data: data, enqueuedAt: tEnq, byteCount: size)
    }

    private func writeToTerminal(
        _ terminal: Stage1ExecutionTerminalIO,
        data: Data,
        enqueuedAt: Double? = nil,
        byteCount: Int? = nil
    ) {
        let tEnq = enqueuedAt ?? TerminalRedrawLog.nowMs()
        let size = byteCount ?? data.count
        inputQueue.async {
            let tDeq = TerminalRedrawLog.nowMs()
            let completed = DispatchSemaphore(value: 0)
            Task {
                await terminal.write(data)
                completed.signal()
            }
            completed.wait()
            let tWrite = TerminalRedrawLog.nowMs()
            TerminalRedrawLog.log(String(format: "sendInput bytes=%d enq->deq=%.1fms write=%.1fms",
                size, tDeq - tEnq, tWrite - tDeq))
        }
    }

    func clearScreen() {
        // Send "clear" command to the shell so it redraws the prompt
        if let data = "clear\n".data(using: .utf8) {
            sendInput(data)
        }
        // Clear scrollback buffer for a completely fresh view
        emulator.activeBuffer.clearScrollback()
    }

    func handleResize(cols: Int, rows: Int) {
        emulator.resize(cols: cols, rows: rows)
        terminalStateLock.lock()
        currentColumns = cols
        currentRows = rows
        let terminal = terminalIO
        terminalStateLock.unlock()
        terminal?.resize(cols, rows)
    }
}

// MARK: - Quick Command Button

struct QuickCommandButton: View {
    let label: String
    let icon: String
    var isActive: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption)
                Text(label)
                    .font(.caption)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(isActive ? Color.blue : Color(white: 0.25))
            .foregroundColor(isActive ? .white : .green)
            .cornerRadius(6)
        }
    }
}

#Preview {
    NavigationStack {
        ISHTerminalView()
    }
}
