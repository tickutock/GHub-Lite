import Foundation
import IOKit
import IOKit.hid

public struct HIDEndpoint: Sendable {
    public let vendorID: Int
    public let productID: Int
    public let product: String
    public let usagePage: Int
    public let usage: Int
}

public final class HIDPPTransport: @unchecked Sendable {
    public private(set) var endpoint: HIDEndpoint?
    private var manager: IOHIDManager?
    private var device: IOHIDDevice?
    private var reportBuffer: UnsafeMutablePointer<UInt8>
    private let reportCapacity = 64
    private let thread = HIDRunLoopThread()
    private let lock = NSLock()
    private var pending: [Pending] = []
    private let softwareID: UInt8 = 0xA
    private var opened = false
    private var prefixReportID = false
    public private(set) var recentReports: [[UInt8]] = []

    public func reportSnapshot() -> [[UInt8]] {
        lock.lock()
        defer { lock.unlock() }
        return recentReports
    }

    public init() {
        reportBuffer = .allocate(capacity: reportCapacity)
        reportBuffer.initialize(repeating: 0, count: reportCapacity)
    }

    deinit {
        close()
        reportBuffer.deinitialize(count: reportCapacity)
        reportBuffer.deallocate()
    }

    public func open() throws {
        thread.startIfNeeded()
        guard let runLoop = thread.runLoop else { throw HIDPPError.notOpen }
        var caught: Error?
        let semaphore = DispatchSemaphore(value: 0)
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { [self] in
            do {
                try self.openOnRunLoop()
            } catch {
                caught = error
            }
            semaphore.signal()
        }
        CFRunLoopWakeUp(runLoop)
        semaphore.wait()
        if let caught { throw caught }
    }

    public func close() {
        guard let runLoop = thread.runLoop else { return }
        let semaphore = DispatchSemaphore(value: 0)
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { [self] in
            self.closeOnRunLoop()
            semaphore.signal()
        }
        CFRunLoopWakeUp(runLoop)
        semaphore.wait()
    }

    public func request(deviceIndex: UInt8, featureIndex: UInt8, function: UInt8, params: [UInt8], long: Bool = false) async throws -> [UInt8] {
        guard opened, device != nil else { throw HIDPPError.notOpen }
        let payload = outputReport(deviceIndex: deviceIndex, featureIndex: featureIndex, function: function, params: params, long: long)
        let reportID: CFIndex = long ? 0x11 : 0x10

        return try await withCheckedThrowingContinuation { continuation in
            let item = Pending(
                deviceIndex: deviceIndex,
                featureIndex: featureIndex,
                function: function,
                softwareID: softwareID,
                continuation: continuation
            )
            lock.lock()
            pending.append(item)
            lock.unlock()

            var status = send(payload, reportID: reportID)
            if status == IOReturn(bitPattern: UInt32(0xE0005000)) {
                prefixReportID.toggle()
                status = reopenAndSend(deviceIndex: deviceIndex, featureIndex: featureIndex, function: function, params: params)
            }
            if status != KERN_SUCCESS {
                finish(item, result: .failure(.transport(status)))
                return
            }

            let token = item.id
            let timeoutSeconds: Double = long ? 2.0 : 1.2
            DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSeconds) { [weak self] in
                self?.timeout(token)
            }
        }
    }

    private func outputReport(deviceIndex: UInt8, featureIndex: UInt8, function: UInt8, params: [UInt8], long: Bool) -> [UInt8] {
        let reportID: UInt8 = long ? 0x11 : 0x10
        var body = [UInt8](repeating: 0, count: long ? 19 : 6)
        body[0] = deviceIndex
        body[1] = featureIndex
        body[2] = (function << 4) | softwareID
        let room = body.count - 3
        for (offset, byte) in params.enumerated() where offset < room {
            body[3 + offset] = byte
        }
        if prefixReportID {
            return [reportID] + body
        }
        return body
    }

    private func reopenAndSend(deviceIndex: UInt8, featureIndex: UInt8, function: UInt8, params: [UInt8]) -> IOReturn {
        guard let runLoop = thread.runLoop else { return kIOReturnNotOpen }
        var status = kIOReturnError
        let semaphore = DispatchSemaphore(value: 0)
        let payload = outputReport(deviceIndex: deviceIndex, featureIndex: featureIndex, function: function, params: params, long: false)
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { [self] in
            self.closeOnRunLoop(cancelPending: false)
            do {
                try self.openOnRunLoop()
                status = payload.withUnsafeBufferPointer { buffer in
                    guard let base = buffer.baseAddress, let device = self.device else { return kIOReturnNotOpen }
                    return IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0x10, base, buffer.count)
                }
            } catch let error as HIDPPError {
                if case let .transport(code) = error { status = code }
            } catch {
                status = kIOReturnError
            }
            semaphore.signal()
        }
        CFRunLoopWakeUp(runLoop)
        semaphore.wait()
        return status
    }

    private func send(_ payload: [UInt8], reportID: CFIndex) -> IOReturn {
        guard let device, let runLoop = thread.runLoop else { return kIOReturnNotOpen }
        var status = kIOReturnError
        let semaphore = DispatchSemaphore(value: 0)
        let bytes = payload
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) {
            status = bytes.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return kIOReturnBadArgument }
                return IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, reportID, base, buffer.count)
            }
            semaphore.signal()
        }
        CFRunLoopWakeUp(runLoop)
        semaphore.wait()
        return status
    }

    private func openOnRunLoop() throws {
        closeOnRunLoop(cancelPending: false)
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = manager
        let match: [String: Any] = [
            kIOHIDVendorIDKey: 0x046D,
            kIOHIDPrimaryUsagePageKey: 0xFF00,
        ]
        IOHIDManagerSetDeviceMatching(manager, match as CFDictionary)
        let openStatus = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        guard openStatus == KERN_SUCCESS else { throw HIDPPError.transport(openStatus) }
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)

        guard let rawSet = IOHIDManagerCopyDevices(manager) else {
            throw HIDPPError.notOpen
        }
        let set = rawSet as! Set<IOHIDDevice>
        guard let chosen = set.first(where: { device in
            let page = (IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsagePageKey as CFString) as? NSNumber)?.intValue
            return page == 0xFF00
        }) ?? set.first else {
            throw HIDPPError.notOpen
        }
        device = chosen
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(chosen, reportBuffer, reportCapacity, hidInputCallback, context)
        IOHIDDeviceScheduleWithRunLoop(chosen, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        let deviceStatus = IOHIDDeviceOpen(chosen, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
        guard deviceStatus == KERN_SUCCESS else { throw HIDPPError.transport(deviceStatus) }
        endpoint = HIDEndpoint(
            vendorID: number(chosen, kIOHIDVendorIDKey),
            productID: number(chosen, kIOHIDProductIDKey),
            product: (IOHIDDeviceGetProperty(chosen, kIOHIDProductKey as CFString) as? String) ?? "Logitech",
            usagePage: number(chosen, kIOHIDPrimaryUsagePageKey),
            usage: number(chosen, kIOHIDPrimaryUsageKey)
        )
        opened = true
    }

    private func closeOnRunLoop(cancelPending: Bool = true) {
        if let device {
            IOHIDDeviceRegisterInputReportCallback(device, reportBuffer, reportCapacity, nil, nil)
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        if let manager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        device = nil
        manager = nil
        opened = false
        endpoint = nil
        guard cancelPending else { return }
        lock.lock()
        let leftover = pending
        pending.removeAll()
        lock.unlock()
        for item in leftover {
            item.continuation.resume(throwing: HIDPPError.notOpen)
        }
    }

    fileprivate func handle(reportID: UInt32, bytes: [UInt8]) {
        lock.lock()
        recentReports.append([UInt8(reportID & 0xFF)] + bytes)
        if recentReports.count > 12 { recentReports.removeFirst(recentReports.count - 12) }
        lock.unlock()
        guard let report = HIDPPIncomingReport.parse(bytes) else { return }

        lock.lock()
        guard let index = pending.firstIndex(where: {
            report.matches(
                deviceIndex: $0.deviceIndex,
                featureIndex: $0.featureIndex,
                function: $0.function,
                softwareID: $0.softwareID
            )
        }) else {
            lock.unlock()
            return
        }
        let item = pending.remove(at: index)
        lock.unlock()

        if report.isError {
            item.continuation.resume(throwing: HIDPPError.device(code: report.errorCode, payload: report.params))
        } else {
            item.continuation.resume(returning: report.params)
        }
    }

    private func timeout(_ id: UUID) {
        lock.lock()
        guard let index = pending.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return
        }
        let item = pending.remove(at: index)
        lock.unlock()
        item.continuation.resume(throwing: HIDPPError.timeout)
    }

    private func finish(_ item: Pending, result: Result<[UInt8], HIDPPError>) {
        lock.lock()
        pending.removeAll { $0.id == item.id }
        lock.unlock()
        item.continuation.resume(with: result)
    }

    private func number(_ device: IOHIDDevice, _ key: String) -> Int {
        (IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber)?.intValue ?? 0
    }
}

private final class Pending {
    let id = UUID()
    let deviceIndex: UInt8
    let featureIndex: UInt8
    let function: UInt8
    let softwareID: UInt8
    let continuation: CheckedContinuation<[UInt8], Error>

    init(deviceIndex: UInt8, featureIndex: UInt8, function: UInt8, softwareID: UInt8, continuation: CheckedContinuation<[UInt8], Error>) {
        self.deviceIndex = deviceIndex
        self.featureIndex = featureIndex
        self.function = function
        self.softwareID = softwareID
        self.continuation = continuation
    }
}

private func hidInputCallback(
    context: UnsafeMutableRawPointer?,
    result: IOReturn,
    sender: UnsafeMutableRawPointer?,
    type: IOHIDReportType,
    reportID: UInt32,
    report: UnsafeMutablePointer<UInt8>,
    length: CFIndex
) {
    guard result == KERN_SUCCESS, let context, length > 0 else { return }
    let bytes = Array(UnsafeBufferPointer(start: report, count: length))
    let transport = Unmanaged<HIDPPTransport>.fromOpaque(context).takeUnretainedValue()
    transport.handle(reportID: reportID, bytes: bytes)
}

private final class HIDRunLoopThread: Thread {
    private let ready = DispatchSemaphore(value: 0)
    private var _runLoop: CFRunLoop?
    var runLoop: CFRunLoop? { _runLoop }

    func startIfNeeded() {
        if _runLoop != nil { return }
        name = "ghublite.hid"
        qualityOfService = .userInitiated
        start()
        ready.wait()
    }

    override func main() {
        let loop = CFRunLoopGetCurrent()
        _runLoop = loop
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) {
            self.ready.signal()
        }
        CFRunLoopRun()
    }
}
