//
//  EjectButton.swift
//  DiskBop
//

import AppKit
import DiskBopCore
import SwiftUI

enum VolumeEjection {
    typealias Request = @Sendable (DiscoveredVolume) async -> Result<Void, Problem>

    enum Problem: Error, Equatable {
        case changed
        case busy
        case refused(String)

        var message: String {
            switch self {
            case .changed:
                "The disk changed or is no longer available. Check the connected disks and try again."
            case .busy:
                "Wait for DiskBop to finish moving files, then try again."
            case .refused(let message):
                "\(message) Close any open files on this disk and try again, or eject it in Finder."
            }
        }
    }

    /// The selection is the volume, never the subfolder the user granted.
    /// Use the normal macOS request. Never force a busy disk to unmount.
    static func send(_ volume: DiscoveredVolume) async -> Result<Void, Problem> {
        await ScanThread.run("eject", quality: .userInitiated) {
            guard volume.canEject, let url = volume.url,
                  let mounted = VolumeCatalog.ejectionTarget(at: url), mounted.canEject,
                  mounted.identity == volume.identity else { return .failure(.changed) }
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: url)
                return .success(())
            } catch {
                return .failure(.refused(error.localizedDescription))
            }
        }
    }
}

extension AppModel {
    func eject(_ disk: Disk, using request: VolumeEjection.Request = VolumeEjection.send) async {
        guard disks.contains(where: { $0 === disk }), disk.canEject, !disk.isEjecting else { return }
        guard !((isTrashing || offloadRun != nil) && diskWork.isWorking(on: disk.identity)) else {
            disk.ejectIssue = VolumeEjection.Problem.busy.message
            return
        }

        let scope = disk.scopeID
        let volume = disk.volume
        disk.isEjecting = true
        disk.ejectIssue = nil
        let wasReading = disk.scanToken != nil || disk.duplicateStop != nil || disk.readToken != nil
        stopFileUpdates(for: disk)
        stopFindingDuplicates(on: disk)
        cancelMedia(for: disk)
        if selectedDisk === disk { leaveSift() }
        disk.recoveryTask?.cancel()
        await disk.recoveryTask?.value
        if wasReading { try? await Task.sleep(for: .milliseconds(150)) }
        guard !Task.isCancelled, disk.isEjecting, disk.scopeID == scope,
              disk.volume.url == volume.url, disk.canEject else {
            if disk.scopeID == scope { resumeAfterEjectFailure(disk) }
            return
        }
        let outcome = await request(volume)
        // didUnmount can arrive before AppKit returns, followed even by a
        // new mount of the same volume. Never touch that new connection.
        guard disk.scopeID == scope, disk.volume.url == volume.url,
              disks.contains(where: { $0 === disk }) else { return }
        switch outcome {
        case .success:
            let temporary = disk.volume.isTemporaryImage
            let selected = selectedDisk === disk
            disk.volume = DiskRecord(disk).rememberedDisk().volume
            disk.isRememberedOnly = true
            release(disk)
            if selected { select(.disks) }
            if temporary { disks.removeAll { $0 === disk } }
            scheduleCapacityChecks()
            saveRecords()
        case .failure(let problem):
            disk.ejectIssue = problem.message
            resumeAfterEjectFailure(disk)
        }
    }

    private func resumeAfterEjectFailure(_ disk: Disk) {
        disk.isEjecting = false
        guard disk.volume.isMounted else { return }
        startWatching(disk)
        if disk.watcher != nil { catchUpWhileAway(disk) }
    }
}

struct EjectButton: View {
    let model: AppModel
    let disk: Disk
    @State private var problem: String?

    var body: some View {
        if disk.canEject {
            Button {
                Task {
                    await model.eject(disk)
                    problem = disk.ejectIssue
                }
            } label: {
                ZStack {
                    if disk.isEjecting {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "eject.fill")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Palette.inkSoft)
                    }
                }
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
            }
            .disabled(disk.isEjecting)
            .buttonStyle(.plain)
            .help("Eject \(disk.volume.name)")
            .accessibilityLabel("Eject \(disk.volume.name)")
            .alert(
                "Couldn’t eject “\(disk.volume.name)”",
                isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })
            ) {
                Button("OK") { problem = nil }
            } message: {
                Text(problem ?? "")
            }
        }
    }
}
