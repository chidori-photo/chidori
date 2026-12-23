import Dispatch

/// Calls a function whenever macOS runs short of memory, for as long as this object
/// exists.
final class MemoryPressureObserver: Sendable {
    private let source: any DispatchSourceMemoryPressure

    init(onPressure: @escaping @Sendable () -> Void) {
        source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical])
        source.setEventHandler(handler: onPressure)
        source.activate()
    }

    deinit {
        source.cancel()
    }
}
