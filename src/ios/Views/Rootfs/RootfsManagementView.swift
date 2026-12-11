//
//  RootfsManagementView.swift
//  MinisApp
//
//  UI for managing rootfs (reset, backup, restore)
//

/**
 * [INPUT]: depends on RootImageManager for sparse-image state and destructive reset operations, and on SwiftUI for presentation
 * [OUTPUT]: exports RootfsManagementView, RootfsManagementViewModel, and ContainerNetworkSection
 * [POS]: settings UI for the opaque Swipterm root image; it does not browse ext4 as a host directory
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */

import SwiftUI

struct RootfsManagementView: View {
    @StateObject private var viewModel = RootfsManagementViewModel()

    var body: some View {
        List {
            Section("Status") {
                HStack {
                    // The label used to be a hardcoded Text("Installed"), which
                    // read as a claim rather than a field name: with no root image
                    // present the row said "Installed ❌", contradicting both the
                    // icon and the "Install Root Image" action right below it. Use a
                    // neutral field name and put the state in the value.
                    Text("Status")
                    Spacer()
                    Text(viewModel.isInstalled ? "Installed" : "Not Installed")
                        .foregroundStyle(.secondary)
                    Image(systemName: viewModel.isInstalled ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundColor(viewModel.isInstalled ? .green : .red)
                }

                if viewModel.isInstalled {
                    HStack {
                        Text("Allocated Size")
                        Spacer()
                        if viewModel.rootfsSize > 0 {
                            Text(viewModel.formattedSize)
                                .foregroundColor(.secondary)
                        } else {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }

                    HStack {
                        Text("Path")
                        Spacer()
                        Text(viewModel.rootfsPath)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }

            if viewModel.isInstalled {
                MirrorsSectionView()
            }

            // Swipterm engine: AOJIT images are iSH-only, so this build reports SwiptermKit's own AOT blocks and JIT.
            if viewModel.isInstalled {
                SwiptermEngineSection()
            }

            // [T-container-network-dns GH#396]
            ContainerNetworkSection()

            Section("Actions") {
                if !viewModel.isInstalled {
                    Button(action: { viewModel.install() }) {
                        Label {
                            Text("Install Root Image")
                        } icon: {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.green, in: Circle())
                        }
                    }
                    .disabled(viewModel.isProcessing)
                } else {
                    Button(action: { viewModel.showResetConfirmation = true }) {
                        Label {
                            Text("Reset Root Image")
                        } icon: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.orange, in: Circle())
                        }
                    }
                    .disabled(viewModel.isProcessing)

                    Button(action: { viewModel.showResetWithBackupConfirmation = true }) {
                        Label {
                            Text("Reset & Backup User Data")
                        } icon: {
                            Image(systemName: "archivebox.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.indigo, in: Circle())
                        }
                    }
                    .disabled(viewModel.isProcessing)
                }

                if viewModel.hasBackup {
                    Button(action: { viewModel.restoreBackup() }) {
                        Label {
                            Text("Restore User Data")
                        } icon: {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.teal, in: Circle())
                        }
                    }
                    .disabled(viewModel.isProcessing || !viewModel.isInstalled)
                }
            }

            if viewModel.isProcessing {
                Section {
                    HStack {
                        ProgressView()
                        Text(viewModel.statusMessage)
                            .foregroundColor(.secondary)
                    }
                }
            }

            if let message = viewModel.resultMessage {
                Section {
                    Text(message)
                        .font(.callout)
                        .foregroundColor(viewModel.lastOperationSuccess ? .green : .red)
                }
            }

            Section("Info") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("About the Root Image")
                        .font(.headline)

                    Text("The root image contains the Alpine Linux filesystem as an opaque sparse ext4 image. Resetting replaces the installed image with a fresh seed; guest data inside the replaced image becomes inaccessible to the app.")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    Text("• Reset: shut down, quarantine the old image, and install a fresh sparse image\n• Backup: export /root only when the runtime export hook is available\n• Quarantine: retained for recovery/forensics, not mounted or browsed")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
        .navigationTitle("Root Image Management")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            viewModel.refresh()
        }
        .alert("Reset Root Image?", isPresented: $viewModel.showResetConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) {
                viewModel.resetRootfs(keepUserData: false)
            }
        } message: {
            Text("This destructively replaces the root image. Guest data inside the current image will no longer be available to the app. The old image is quarantined rather than deleted, but it is not a user-data backup.")
        }
        .alert("Reset with Backup?", isPresented: $viewModel.showResetWithBackupConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Reset & Backup", role: .destructive) {
                viewModel.resetRootfs(keepUserData: true)
            }
        } message: {
            Text("This attempts to export /root through the runtime file-system hook, then destructively resets the root image. If the export hook is unavailable, the reset is not started.")
        }
    }
}

class RootfsManagementViewModel: ObservableObject {
    @Published var isInstalled = false
    @Published var isProcessing = false
    @Published var statusMessage = ""
    @Published var resultMessage: String?
    @Published var lastOperationSuccess = false
    @Published var rootfsSize: Int64 = 0
    @Published var hasBackup = false
    @Published var showResetConfirmation = false
    @Published var showResetWithBackupConfirmation = false

    private var backupURL: URL?

    var rootfsPath: String {
        RootImageManager.shared.rootImagePath.path
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: rootfsSize, countStyle: .file)
    }

    func refresh() {
        isInstalled = RootImageManager.shared.isInstalled

        if isInstalled {
            DispatchQueue.global(qos: .utility).async {
                do {
                    let size = try RootImageManager.shared.diskUsage().allocatedBytes
                    DispatchQueue.main.async {
                        self.rootfsSize = size
                    }
                } catch {
                    print("Failed to get rootfs size: \(error)")
                }
            }
        }
    }

    func install() {
        isProcessing = true
        statusMessage = "Installing root image..."
        resultMessage = nil

        Task.detached(priority: .userInitiated) {
            do {
                try await RootImageManager.shared.installIfNeeded()

                await MainActor.run {
                    self.isProcessing = false
                    self.lastOperationSuccess = true
                    self.resultMessage = "✅ Root image installed successfully"
                    self.refresh()
                }
            } catch {
                await MainActor.run {
                    self.isProcessing = false
                    self.lastOperationSuccess = false
                    self.resultMessage = "❌ Installation failed: \(error.localizedDescription)"
                }
            }
        }
    }

    func resetRootfs(keepUserData: Bool) {
        isProcessing = true
        statusMessage = keepUserData ? "Exporting /root and resetting..." : "Resetting root image..."
        resultMessage = nil

        Task.detached(priority: .userInitiated) {
            do {
                let backup = try await RootImageManager.shared.reset(keepUserData: keepUserData)
                await MainActor.run {
                    self.isProcessing = false
                    self.lastOperationSuccess = true
                    self.backupURL = backup
                    self.hasBackup = backup != nil
                    self.resultMessage = keepUserData
                        ? "✅ Root image reset after /root export"
                        : "✅ Root image reset; old image quarantined"
                    self.refresh()
                }
            } catch {
                await MainActor.run {
                    self.isProcessing = false
                    self.lastOperationSuccess = false
                    self.resultMessage = "❌ Reset failed: \(error.localizedDescription)"
                }
            }
        }
    }

    func restoreBackup() {
        guard let backupURL = backupURL else {
            resultMessage = "❌ No backup available"
            return
        }

        isProcessing = true
        statusMessage = "Restoring user data..."
        resultMessage = nil

        Task.detached(priority: .userInitiated) {
            do {
                try await RootImageManager.shared.restoreUserData(from: backupURL)
                await MainActor.run {
                    self.isProcessing = false
                    self.lastOperationSuccess = true
                    self.resultMessage = "✅ User data restored successfully"
                    self.refresh()
                }
            } catch {
                await MainActor.run {
                    self.isProcessing = false
                    self.lastOperationSuccess = false
                    self.resultMessage = "❌ Restore failed: \(error.localizedDescription)"
                }
            }
        }
    }
}

#Preview {
    NavigationStack {
        RootfsManagementView()
    }
}

// MARK: - Container Network [T-container-network-dns GH#396]

/// DNS for the Shell Container: follow the system (Auto, default) or use the
/// servers entered here (Custom). Parsing, validation and the resolv.conf
/// content live in `ContainerDnsSettings` (NetworkMonitor.swift); this view
/// only edits the two settings and applies them.
struct ContainerNetworkSection: View {
    @AppStorage(ContainerDnsSettings.modeKey) private var modeRaw = ContainerDnsSettings.Mode.auto.rawValue
    @AppStorage(ContainerDnsSettings.serversKey) private var savedServers = ""
    @State private var draft = ""
    @State private var inUse: [String] = []

    private var mode: ContainerDnsSettings.Mode { ContainerDnsSettings.Mode(rawValue: modeRaw) ?? .auto }
    private var parsed: ContainerDnsSettings.Parsed { ContainerDnsSettings.parse(draft) }
    private var draftChanged: Bool { parsed.servers != ContainerDnsSettings.parse(savedServers).servers }

    var body: some View {
        Section {
            Picker("DNS Mode", selection: Binding(get: { mode }, set: { setMode($0) })) {
                Text("Auto").tag(ContainerDnsSettings.Mode.auto)
                Text("Custom").tag(ContainerDnsSettings.Mode.custom)
            }
            if mode == .custom {
                TextField("One IPv4 or IPv6 address per line", text: $draft, axis: .vertical)
                    .lineLimit(2...6)
                    .font(.system(.body, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.numbersAndPunctuation)
                if !parsed.invalid.isEmpty {
                    Text("Not a valid IPv4 or IPv6 address: \(parsed.invalid.joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(.red)
                } else if parsed.servers.isEmpty {
                    Text("Enter at least one DNS server. Until then the system DNS is used.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Button("Save DNS Servers") { save() }
                    .disabled(!parsed.invalid.isEmpty || parsed.servers.isEmpty || !draftChanged)
            }
            if !inUse.isEmpty {
                LabeledContent("In Use", value: inUse.joined(separator: "\n"))
                    .font(.system(.footnote, design: .monospaced))
            }
        } header: {
            Text("Container Network")
        } footer: {
            Text(mode == .auto
                 ? "Auto follows the system DNS and updates on every network change. Keep Auto when a proxy app runs in Fake-IP or TUN mode, or a VPN provides DNS."
                 : "Custom writes only these servers to the container's /etc/resolv.conf and keeps them when the network changes. Separate addresses with new lines or commas; Linux uses the first 3.")
        }
        .onAppear {
            draft = ContainerDnsSettings.parse(savedServers).servers.joined(separator: "\n")
            refreshInUse()
        }
    }

    private func setMode(_ newMode: ContainerDnsSettings.Mode) {
        modeRaw = newMode.rawValue
        apply()
    }

    private func save() {
        let result = parsed
        guard result.invalid.isEmpty, !result.servers.isEmpty else { return }
        savedServers = result.servers.joined(separator: "\n")
        draft = savedServers
        apply()
    }

    /// Rewrite the container's resolv.conf now, the same way a network change does.
    private func apply() {
        ISHKernel.shared.refreshDns()
        refreshInUse()
    }

    /// The nameservers the container is using right now, read back from the
    /// host file bind-mounted as /etc/resolv.conf.
    private func refreshInUse() {
        let url = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MinisChat/dns/resolv.conf")
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        inUse = text.split(separator: "\n")
            .filter { $0.hasPrefix("nameserver ") }
            .map { String($0.dropFirst("nameserver ".count)) }
    }
}
