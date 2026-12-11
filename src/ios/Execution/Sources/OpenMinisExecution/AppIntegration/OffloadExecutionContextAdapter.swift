/**
 * [INPUT]: depends on facade ExecutionContext/MinisExecutionLayout/ExternalMountSpec and OffloadExecutionContext/GuestMountTable
 * [OUTPUT]: exports OffloadExecutionContextAdapter and SwiptermOffloadExecutionContextProvider
 * [POS]: explicit adapter in src/ios/Execution that converts facade execution identity and mount state into the offload bridge invocation context
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation

public enum OffloadExecutionContextAdapter {
    /// Build the stable `/var/minis` host mount table visible inside the
    /// command-private namespace. Root remains guest-image backed; host roots
    /// are longest-prefix entries below it.
    public static func mountTable(
        layout: MinisExecutionLayout,
        sessionID: String?,
        externalMounts: [ExternalMountSpec]
    ) -> GuestMountTable {
        var mounts = [GuestMount(guestPrefix: "/", backing: .guestImage)]
        for bucket in layout.globalBuckets {
            mounts.append(GuestMount(
                guestPrefix: bucket.guestPath,
                backing: .hostDirectory(path: bucket.hostURL.path, readOnly: false)
            ))
        }
        if let sessionID, !sessionID.isEmpty {
            for bucket in MinisExecutionLayout.sessionBucketNames {
                mounts.append(GuestMount(
                    guestPrefix: layout.guestPath(forSessionBucket: bucket),
                    backing: .hostDirectory(
                        path: layout.sessionBucketHostURL(sessionID: sessionID, bucket: bucket).path,
                        readOnly: false
                    )
                ))
            }
        }
        for mount in externalMounts {
            mounts.append(GuestMount(
                guestPrefix: mount.linuxDir,
                backing: .hostDirectory(path: mount.hostPath, readOnly: mount.readOnly)
            ))
        }
        return GuestMountTable(mounts: mounts)
    }

    /// Direct facade→offload context conversion required by the migration
    /// contract. Identity, cwd, and environment are copied explicitly; no
    /// thread-local fs_context is consulted or propagated as authoritative state.
    public static func offloadContext(
        from facadeContext: ExecutionContext,
        layout: MinisExecutionLayout,
        externalMounts: [ExternalMountSpec],
        invocationID: UUID = UUID(),
        timeout: TimeInterval? = nil,
        cancellationGrace: TimeInterval? = nil
    ) throws -> OffloadExecutionContext {
        try facadeContext.validate()
        return OffloadExecutionContext(
            invocationID: invocationID,
            sessionID: facadeContext.sessionID,
            ownerID: facadeContext.ownerID,
            filesystemRoutingToken: nil,
            workingDirectory: facadeContext.workingDirectory,
            environment: facadeContext.environment,
            mountTable: mountTable(
                layout: layout,
                sessionID: facadeContext.sessionID,
                externalMounts: externalMounts
            ),
            timeout: timeout,
            cancellationGrace: cancellationGrace
        )
    }
}

/// Coordinator-backed implementation of the offload bridge's public context
/// provider seam. HostCommandInvocation carries only argv/env/cwd, so the
/// session identity arrives through the environment that the facade itself
/// deliberately injected when spawning the guest process. That environment is
/// a transport correlation input here; the returned object is fully explicit.
public struct SwiptermOffloadExecutionContextProvider: OffloadExecutionContextProviding {
    private let coordinator: SwiptermExecutionCoordinator

    public init(coordinator: SwiptermExecutionCoordinator) {
        self.coordinator = coordinator
    }

    public func makeContext(for metadata: OffloadInvocationMetadata) async throws -> OffloadExecutionContext {
        let layout = await coordinator.layoutSnapshot()
        let externalMounts = await coordinator.externalMountSnapshot()
        let timing = await coordinator.timingSnapshot()
        let environment = metadata.environment
        let sessionID = environment[OffloadExecutionEnvironment.sessionID]
        let ownerID = environment[OffloadExecutionEnvironment.ownerID]

        if let sessionID {
            let facadeContext = ExecutionContext(
                sessionID: sessionID,
                ownerID: ownerID,
                workingDirectory: metadata.workingDirectory,
                environment: environment
            )
            return try OffloadExecutionContextAdapter.offloadContext(
                from: facadeContext,
                layout: layout,
                externalMounts: externalMounts,
                timeout: timing.defaultCommandTimeout,
                cancellationGrace: timing.cancellationGrace
            )
        }

        return OffloadExecutionContext(
            sessionID: nil,
            ownerID: ownerID,
            filesystemRoutingToken: nil,
            workingDirectory: metadata.workingDirectory,
            environment: environment,
            mountTable: OffloadExecutionContextAdapter.mountTable(
                layout: layout,
                sessionID: nil,
                externalMounts: externalMounts
            ),
            timeout: timing.defaultCommandTimeout,
            cancellationGrace: timing.cancellationGrace
        )
    }
}
