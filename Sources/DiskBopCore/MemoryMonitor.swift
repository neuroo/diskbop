//
//  MemoryMonitor.swift
//  DiskBopCore
//

import Dispatch

/// Subscribe only to state transitions. Idle disk watching has no polling cost.
public final class MemoryMonitor: Sendable {
    public enum Level: Sendable { case normal, warning, critical }

    private let source: DispatchSourceMemoryPressure

    public init(_ notify: @escaping @MainActor @Sendable (Level) -> Void) {
        let monitor = DispatchSource.makeMemoryPressureSource(
            eventMask: [.normal, .warning, .critical], queue: .main
        )
        self.source = monitor
        monitor.setEventHandler { [weak self] in
            guard let event = self?.source.data else { return }
            let level: Level = event.contains(.critical) ? .critical :
                event.contains(.warning) ? .warning : .normal
            MainActor.assumeIsolated { notify(level) }
        }
        monitor.resume()
    }

    deinit { source.cancel() }
}
