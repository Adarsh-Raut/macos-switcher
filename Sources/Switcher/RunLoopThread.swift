import Foundation

/// A dedicated thread with its own run loop. Used so that the keyboard event tap
/// and Accessibility (AX) calls never run on — or get blocked by — the main thread.
final class RunLoopThread: Thread {
    private var runLoop: CFRunLoop?
    private let ready = DispatchSemaphore(value: 0)

    init(name: String, qos: QualityOfService) {
        super.init()
        self.name = name
        self.qualityOfService = qos
    }

    override func start() {
        super.start()
        ready.wait()
    }

    override func main() {
        runLoop = CFRunLoopGetCurrent()
        // A port keeps the run loop alive even when nothing else is attached yet.
        RunLoop.current.add(NSMachPort(), forMode: .default)
        ready.signal()
        while !isCancelled {
            RunLoop.current.run(mode: .default, before: .distantFuture)
        }
    }

    func async(_ block: @escaping () -> Void) {
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue, block)
        CFRunLoopWakeUp(runLoop)
    }

    func sync(_ block: @escaping () -> Void) {
        if Thread.current === self { block(); return }
        let done = DispatchSemaphore(value: 0)
        async { block(); done.signal() }
        done.wait()
    }
}
