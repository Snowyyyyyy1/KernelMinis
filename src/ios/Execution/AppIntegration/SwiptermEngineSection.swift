/**
 * [INPUT]: depends on SwiftUI, SwiptermEngineStatus for the AOT and JIT state, and LinuxRuntime for the AOT switch
 * [OUTPUT]: exports SwiptermEngineSection, the Rootfs settings section for the Swipterm engine's code generation
 * [POS]: replaces the iSH AOJIT section on the Rootfs page; AOJIT images belong to the iSH user-mode engine and cannot run on SwiptermKit, whose own ahead-of-time blocks and JIT are reported here
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import SwiftUI
import SwiptermKit

struct SwiptermEngineSection: View {
    @State private var aotEnabled = LinuxRuntime.isAOTEnabled
    @State private var statistics = LinuxRuntime.aotStatistics
    @State private var jitPrepared = LinuxRuntime.isJITPrepared
    @State private var jitEnabled = LinuxRuntime.isJITEnabled

    var body: some View {
        Section {
            Toggle(isOn: Binding(
                get: { aotEnabled },
                set: { LinuxRuntime.isAOTEnabled = $0; refresh() }
            )) {
                Label("Precompiled Code", systemImage: "bolt.horizontal.circle")
            }
            if statistics.tablePages == 0 {
                Text("This build contains no precompiled code.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if LinuxRuntime.aotTableState == .rejected {
                Text("The precompiled code was made for a different CPU or engine version and is not used on this device.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else {
                row("Linked into the app", "\(statistics.tableBlocks) blocks in \(statistics.tablePages) pages")
                row("In use this session", usage)
            }
            row("JIT", jitPrepared ? (jitEnabled ? "Active" : "Prepared, switched off") : "Not available")
        } header: {
            Text("Execution Engine")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Precompiled blocks run common code (the kernel, musl, BusyBox and the packages recorded for this build) as native code instead of emulating it. They need no debugger and work in every install. Applies to code loaded after switching.")
                Text("A package that differs from the recorded version runs emulated for the pages that changed.")
                Text("The JIT also compiles code that was not recorded, but iOS grants executable memory only while a debugger is attached.")
            }
        }
        .onAppear(perform: refresh)
    }

    private var usage: String {
        guard statistics.decodedPages > 0 else { return "No guest code loaded yet" }
        let percent = Int((Double(statistics.boundPages) / Double(statistics.decodedPages) * 100).rounded())
        return "\(statistics.boundPages) of \(statistics.decodedPages) code pages (\(percent)%)"
    }

    private func row(_ title: LocalizedStringKey, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
        .font(.callout)
    }

    private func refresh() {
        aotEnabled = LinuxRuntime.isAOTEnabled
        statistics = LinuxRuntime.aotStatistics
        jitPrepared = LinuxRuntime.isJITPrepared
        jitEnabled = LinuxRuntime.isJITEnabled
    }
}
