// What every `VolumeMonitor` does. Covers features/indexing/volume-status.feature.
import AppKit
import Synchronization
import Testing
import ChidoriFileSystem
import ChidoriServices
@testable import ChidoriApp

/// A monitor, and how a test makes a volume come and go for it.
private struct MonitoredVolumes: Sendable {
    let monitor: any VolumeMonitor
    let mount: @Sendable () -> Void
    let unmount: @Sendable () -> Void

    static func fake() -> MonitoredVolumes {
        let monitor = FakeVolumeMonitor()
        return MonitoredVolumes(
            monitor: monitor, mount: { monitor.reportChange() }, unmount: { monitor.reportChange() })
    }

    /// Posts what macOS does, in a notification center of its own.
    static func system() -> MonitoredVolumes {
        let center = NotificationCenter()
        return MonitoredVolumes(
            monitor: SystemVolumeMonitor(center: center),
            mount: { center.post(name: NSWorkspace.didMountNotification, object: nil) },
            unmount: { center.post(name: NSWorkspace.didUnmountNotification, object: nil) })
    }
}

@Test(arguments: [false, true])
func aVolumeMonitorReportsEveryChangeWhileItIsObserved(isSystem: Bool) {
    let volumes = isSystem ? MonitoredVolumes.system() : .fake()
    let first = OpenCounter()
    let second = OpenCounter()
    var observation: (any Sendable)? = volumes.monitor.observe { _ in first.increment() }
    let other = volumes.monitor.observe { _ in second.increment() }

    volumes.unmount()
    #expect(first.value == 1)
    volumes.mount()
    #expect(first.value == 2)

    _ = observation
    observation = nil
    volumes.unmount()
    #expect(first.value == 2)
    #expect(second.value == 3)
    withExtendedLifetime(other) {}
}

@Test func aSystemVolumeMonitorReportsThatTheMacWokeUp() {
    let center = NotificationCenter()
    let reports = Reports()
    let observation = SystemVolumeMonitor(center: center).observe { reports.append($0) }

    center.post(name: NSWorkspace.didWakeNotification, object: nil)

    #expect(reports.all == [.woke])
    withExtendedLifetime(observation) {}
}

private final class Reports: Sendable {
    private let reports = Mutex<[VolumeReport]>([])
    var all: [VolumeReport] { reports.withLock { $0 } }
    func append(_ report: VolumeReport) { reports.withLock { $0.append(report) } }
}
