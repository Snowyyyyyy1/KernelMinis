//
//  RootfsResetButton.swift
//  MinisApp
//
//  Quick reset button component for easy integration
//

/**
 * [INPUT]: depends on RootImageManager for destructive sparse-image reset and SwiftUI for presentation
 * [OUTPUT]: exports RootfsResetButton and RootfsResetToolbarItem
 * [POS]: compact settings control that makes root-image reset destructive semantics explicit
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */

import SwiftUI

/// Quick reset button that can be embedded anywhere in the UI
struct RootfsResetButton: View {
    enum Style {
        case compact  // Small icon button
        case normal   // Regular button
        case prominent // Large styled button
    }

    let style: Style
    let showBackupOption: Bool
    @State private var showResetAlert = false
    @State private var showBackupAlert = false
    @State private var isProcessing = false
    @State private var statusMessage: String?

    init(style: Style = .normal, showBackupOption: Bool = true) {
        self.style = style
        self.showBackupOption = showBackupOption
    }

    var body: some View {
        Group {
            switch style {
            case .compact:
                compactButton
            case .normal:
                normalButton
            case .prominent:
                prominentButton
            }
        }
        .disabled(isProcessing)
        .alert("Reset Root Image?", isPresented: $showResetAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) {
                performReset(keepBackup: false)
            }
        } message: {
            Text("This destructively replaces the root image with a fresh sparse image. Guest data inside the current image will no longer be available to the app. The old image is quarantined for recovery/forensics but is not a user-data backup.")
        }
        .alert("Reset with Backup?", isPresented: $showBackupAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Reset & Backup", role: .destructive) {
                performReset(keepBackup: true)
            }
        } message: {
            Text("This attempts to export /root through the runtime file-system hook before destructively resetting the root image. If the export hook is unavailable, nothing is reset.")
        }
    }

    private var compactButton: some View {
        Menu {
            Button(action: { showResetAlert = true }) {
                Label("Reset All", systemImage: "trash")
            }

            if showBackupOption {
                Button(action: { showBackupAlert = true }) {
                    Label("Reset & Backup", systemImage: "archivebox")
                }
            }
        } label: {
            Image(systemName: "arrow.clockwise.circle")
                .imageScale(.large)
                .foregroundColor(.red)
        }
    }

    private var normalButton: some View {
        Menu {
            Button(action: { showResetAlert = true }) {
                Label("Reset All", systemImage: "trash")
            }

            if showBackupOption {
                Button(action: { showBackupAlert = true }) {
                    Label("Reset & Backup", systemImage: "archivebox")
                }
            }
        } label: {
            Label("Reset Root Image", systemImage: "arrow.clockwise")
                .foregroundColor(.red)
        }
    }

    private var prominentButton: some View {
        VStack(spacing: 12) {
            Button(action: { showResetAlert = true }) {
                Label("Reset Root Image", systemImage: "arrow.clockwise")
                    .font(.headline)
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(Color.red)
                    .foregroundColor(.white)
                    .cornerRadius(12)
            }

            if showBackupOption {
                Button(action: { showBackupAlert = true }) {
                    Label("Reset & Backup", systemImage: "archivebox")
                        .font(.headline)
                        .padding()
                        .frame(maxWidth: .infinity)
                        .background(Color.orange)
                        .foregroundColor(.white)
                        .cornerRadius(12)
                }
            }

            if isProcessing {
                HStack {
                    ProgressView()
                    Text(statusMessage ?? "Processing...")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    private func performReset(keepBackup: Bool) {
        isProcessing = true
        statusMessage = keepBackup ? "Backing up and resetting..." : "Resetting root image..."

        Task.detached(priority: .userInitiated) {
            do {
                let backup = try await RootImageManager.shared.reset(keepUserData: keepBackup)

                await MainActor.run {
                    self.isProcessing = false

                    if keepBackup, let backup = backup {
                        self.statusMessage = "✅ Reset complete. Export at: \(backup.lastPathComponent)"
                    } else {
                        self.statusMessage = "✅ Reset complete; old image quarantined"
                    }

                    // Clear message after 5 seconds
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 5_000_000_000)
                        self.statusMessage = nil
                    }
                }
            } catch {
                await MainActor.run {
                    self.isProcessing = false
                    self.statusMessage = "❌ Error: \(error.localizedDescription)"
                }
            }
        }
    }
}

/// Quick access reset toolbar item
struct RootfsResetToolbarItem: ToolbarContent {
    var body: some ToolbarContent {
        ToolbarItem(placement: .navigationBarTrailing) {
            RootfsResetButton(style: .compact)
        }
    }
}

// MARK: - Usage Examples

/*

 // Example 1: Add to toolbar
 .toolbar {
     RootfsResetToolbarItem()
 }

 // Example 2: Compact icon button
 RootfsResetButton(style: .compact)

 // Example 3: Normal button
 RootfsResetButton(style: .normal)

 // Example 4: Prominent styled buttons
 RootfsResetButton(style: .prominent)

 // Example 5: Reset only (no backup option)
 RootfsResetButton(style: .normal, showBackupOption: false)

 // Example 6: In a Form/List
 Section("Danger Zone") {
     RootfsResetButton(style: .normal)
 }

 // Example 7: Custom layout
 VStack {
     Text("System Management")
         .font(.headline)
     RootfsResetButton(style: .prominent)
 }

 */

#Preview("Compact") {
    NavigationStack {
        VStack {
            RootfsResetButton(style: .compact)
        }
        .navigationTitle("Compact Style")
    }
}

#Preview("Normal") {
    NavigationStack {
        List {
            Section("Actions") {
                RootfsResetButton(style: .normal)
            }
        }
        .navigationTitle("Normal Style")
    }
}

#Preview("Prominent") {
    NavigationStack {
        VStack(spacing: 20) {
            Text("Rootfs Management")
                .font(.title)
                .fontWeight(.bold)

            RootfsResetButton(style: .prominent)
        }
        .padding()
        .navigationTitle("Prominent Style")
    }
}
