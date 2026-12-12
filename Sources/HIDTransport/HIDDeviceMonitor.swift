import Foundation

#if os(macOS)
import IOKit.hid

public final class HIDDeviceMonitor: Sendable {
    private let session: Session
    private let stream: AsyncStream<Void>

    public init() {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.stream = stream
        session = Session(continuation)
    }

    public func events() -> AsyncStream<Void> { stream }

    // The manager is immutable after activation. IOKit serializes callbacks on queue.
    private final class Session: @unchecked Sendable {
        private let manager: IOHIDManager

        init(_ continuation: AsyncStream<Void>.Continuation) {
            let options = IOOptionBits(kIOHIDOptionsTypeNone)
            let manager = IOHIDManagerCreate(kCFAllocatorDefault, options)
            self.manager = manager
            let queue = DispatchQueue(label: "Luthier HID discovery")
            let context = Unmanaged.passRetained(Debounce(queue: queue, continuation: continuation))
            let callback: IOHIDDeviceCallback = { pointer, result, _, _ in
                guard let pointer, result == kIOReturnSuccess else { return }
                Unmanaged<Debounce>.fromOpaque(pointer).takeUnretainedValue().changed()
            }
            IOHIDManagerSetDeviceMatching(manager, nil)
            IOHIDManagerRegisterDeviceMatchingCallback(manager, callback, context.toOpaque())
            IOHIDManagerRegisterDeviceRemovalCallback(manager, callback, context.toOpaque())
            IOHIDManagerSetDispatchQueue(manager, queue)
            let retainedManager = Unmanaged.passRetained(manager)
            IOHIDManagerSetCancelHandler(manager) {
                context.takeRetainedValue().finish()
                retainedManager.release()
            }
            IOHIDManagerActivate(manager)
        }

        deinit { IOHIDManagerCancel(manager) }
    }

    // IOKit callbacks and delayed work are delivered on the same serial queue.
    private final class Debounce: @unchecked Sendable {
        private let queue: DispatchQueue
        private let continuation: AsyncStream<Void>.Continuation
        private var pending: DispatchWorkItem?

        init(queue: DispatchQueue, continuation: AsyncStream<Void>.Continuation) {
            self.queue = queue
            self.continuation = continuation
        }

        func changed() {
            pending?.cancel()
            let continuation = self.continuation
            let work = DispatchWorkItem { continuation.yield(()) }
            pending = work
            queue.asyncAfter(deadline: .now() + .milliseconds(250), execute: work)
        }

        func finish() {
            pending?.cancel()
            continuation.finish()
        }
    }
}
#endif
