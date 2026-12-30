import AppKit
import Foundation

/// An Apple event that the other app, or the system on the way to it,
/// answered with an error. `code` is the OSStatus.
struct AppleEventError: Error, Equatable {
    var code: Int

    /// The process is gone.
    static let processNotFound = -600
    static let connectionInvalid = -609
    static let timedOut = -1712
    /// The user has not allowed Lyris to control the app.
    static let notPermitted = -1743

    /// Errors that say something about the app as a whole, not about the
    /// one property that was asked for.
    var endsTheReading: Bool {
        [Self.processNotFound, Self.connectionInvalid, Self.timedOut, Self.notPermitted].contains(code)
    }
}

/// Four-character codes, written the way scripting dictionaries print them.
func fourCharCode(_ text: String) -> FourCharCode {
    precondition(text.utf8.count == 4, "A four-character code has four bytes")
    return text.utf8.reduce(0) { $0 << 8 | FourCharCode($1) }
}

/// Sends Apple events to one running process, addressed by its process ID.
///
/// An event addressed to a bundle identifier (what AppleScript's
/// `tell application id` does) makes macOS launch the app when it is not
/// running, and for a moment after an app quits macOS still lists it: a
/// script that checked `is running` first then brought it straight back.
/// A process ID names one process and nothing else. When that process is
/// gone the event fails with -600, and nothing can be launched by it.
struct AppleEventTarget {
    let processID: pid_t
    /// Seconds to wait for each answer.
    var timeout: TimeInterval = 2

    private enum Key {
        static let direct = fourCharCode("----")
        static let errorNumber = fourCharCode("errn")
        static let data = fourCharCode("data")
        static let objectClass = fourCharCode("kocl")
        static let desiredClass = fourCharCode("want")
        static let keyForm = fourCharCode("form")
        static let keyData = fourCharCode("seld")
        static let container = fourCharCode("from")
        static let property = fourCharCode("prop")
        static let index = fourCharCode("indx")
        static let name = fourCharCode("name")
        static let objectSpecifier = fourCharCode("obj ")
        static let core = fourCharCode("core")
        static let getData = fourCharCode("getd")
        static let setData = fourCharCode("setd")
        static let countElements = fourCharCode("cnte")
        static let duplicate = fourCharCode("clon")
        static let toLocation = fourCharCode("insh")
        static let insertionLoc = fourCharCode("insl")
        static let insertionObject = fourCharCode("kobj")
        static let insertionPosition = fourCharCode("kpos")
        static let positionEnd = fourCharCode("end ")
    }

    // MARK: Object specifiers

    /// `property of container`; of the application itself without one.
    static func property(_ code: FourCharCode, of container: NSAppleEventDescriptor? = nil) -> NSAppleEventDescriptor {
        specifier(
            desiredClass: Key.property,
            keyForm: Key.property,
            keyData: NSAppleEventDescriptor(typeCode: code),
            container: container
        )
    }

    /// `element index of container`, counted from 1 as scripts do.
    static func element(_ elementClass: FourCharCode, at index: Int, of container: NSAppleEventDescriptor? = nil) -> NSAppleEventDescriptor {
        specifier(
            desiredClass: elementClass,
            keyForm: Key.index,
            keyData: NSAppleEventDescriptor(int32: Int32(index)),
            container: container
        )
    }

    /// `element "name" of container`; of the application itself without one.
    static func element(_ elementClass: FourCharCode, named name: String, of container: NSAppleEventDescriptor? = nil) -> NSAppleEventDescriptor {
        specifier(
            desiredClass: elementClass,
            keyForm: Key.name,
            keyData: NSAppleEventDescriptor(string: name),
            container: container
        )
    }

    private static func specifier(
        desiredClass: FourCharCode,
        keyForm: FourCharCode,
        keyData: NSAppleEventDescriptor,
        container: NSAppleEventDescriptor?
    ) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: desiredClass), forKeyword: Key.desiredClass)
        record.setDescriptor(container ?? NSAppleEventDescriptor.null(), forKeyword: Key.container)
        record.setDescriptor(NSAppleEventDescriptor(enumCode: keyForm), forKeyword: Key.keyForm)
        record.setDescriptor(keyData, forKeyword: Key.keyData)
        return record.coerce(toDescriptorType: Key.objectSpecifier) ?? record
    }

    // MARK: Events

    func get(_ specifier: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor {
        try send(Key.core, Key.getData, direct: specifier) ?? NSAppleEventDescriptor.null()
    }

    func set(_ specifier: NSAppleEventDescriptor, to value: NSAppleEventDescriptor) throws {
        _ = try send(Key.core, Key.setData, direct: specifier, parameters: [(Key.data, value)])
    }

    func count(_ elementClass: FourCharCode, of container: NSAppleEventDescriptor) throws -> Int {
        let answer = try send(
            Key.core,
            Key.countElements,
            direct: container,
            parameters: [(Key.objectClass, NSAppleEventDescriptor(typeCode: elementClass))]
        )
        return Int(answer?.int32Value ?? 0)
    }

    /// Returns false when the caller finds the item already present while
    /// preparing the alternative insertion form. Cancellation throws.
    func duplicate(
        _ specifier: NSAppleEventDescriptor,
        to destination: NSAppleEventDescriptor,
        reverifyDestination: (() throws -> NSAppleEventDescriptor?)? = nil
    ) throws -> Bool {
        do {
            _ = try send(Key.core, Key.duplicate, direct: specifier, parameters: [(Key.toLocation, destination)])
        } catch let error as AppleEventError where !error.endsTheReading {
            let verifiedDestination: NSAppleEventDescriptor
            if let reverifyDestination {
                guard let refreshed = try reverifyDestination() else { return false }
                verifiedDestination = refreshed
            } else {
                verifiedDestination = destination
            }
            let locRecord = NSAppleEventDescriptor.record()
            locRecord.setDescriptor(verifiedDestination, forKeyword: Key.insertionObject)
            locRecord.setDescriptor(NSAppleEventDescriptor(enumCode: Key.positionEnd), forKeyword: Key.insertionPosition)
            let location = locRecord.coerce(toDescriptorType: Key.insertionLoc) ?? locRecord
            _ = try send(Key.core, Key.duplicate, direct: specifier, parameters: [(Key.toLocation, location)])
        }
        return true
    }

    /// Sends one event and waits for the answer. Returns the direct
    /// parameter of the reply, when there is one.
    @discardableResult
    func send(
        _ eventClass: FourCharCode,
        _ eventID: FourCharCode,
        direct: NSAppleEventDescriptor? = nil,
        parameters: [(FourCharCode, NSAppleEventDescriptor)] = []
    ) throws -> NSAppleEventDescriptor? {
        let event = NSAppleEventDescriptor(
            eventClass: eventClass,
            eventID: eventID,
            targetDescriptor: NSAppleEventDescriptor(processIdentifier: processID),
            returnID: -1,       // kAutoGenerateReturnID
            transactionID: 0    // kAnyTransactionID
        )
        if let direct { event.setParam(direct, forKeyword: Key.direct) }
        for (keyword, value) in parameters {
            event.setParam(value, forKeyword: keyword)
        }
        let reply: NSAppleEventDescriptor
        do {
            reply = try event.sendEvent(options: [.waitForReply, .canInteract], timeout: timeout)
        } catch {
            throw AppleEventError(code: (error as NSError).code)
        }
        if let number = reply.paramDescriptor(forKeyword: Key.errorNumber)?.int32Value, number != 0 {
            throw AppleEventError(code: Int(number))
        }
        return reply.paramDescriptor(forKeyword: Key.direct)
    }
}

extension NSAppleEventDescriptor {
    private static let typeType = fourCharCode("type")
    private static let typeDouble = fourCharCode("doub")
    private static let typeBoolean = fourCharCode("bool")

    /// Text, or "" for `missing value` and anything that is not text.
    var scriptText: String {
        guard descriptorType != Self.typeType else { return "" }
        return stringValue ?? ""
    }

    /// A number the way the parsers in LyrisKit read it, or "".
    var scriptNumber: String {
        guard descriptorType != Self.typeType, let number = coerce(toDescriptorType: Self.typeDouble) else { return "" }
        return String(number.doubleValue)
    }

    /// "true", "false", or "" when it is neither.
    var scriptBoolean: String {
        booleanFlag.map { $0 ? "true" : "false" } ?? ""
    }

    /// Boolean value, or nil for `missing value` and non-booleans.
    var booleanFlag: Bool? {
        guard descriptorType != Self.typeType, let flag = coerce(toDescriptorType: Self.typeBoolean) else { return nil }
        return flag.booleanValue
    }

    /// The `want` class code of a resolved object specifier (such as `'cURT'`, `'cShT'`, `'cFlT'`).
    var objectClassCode: FourCharCode? {
        guard let code = forKeyword(fourCharCode("want"))?.typeCodeValue, code != 0 else { return nil }
        return code
    }

    /// The 1-based absolute index of an index-addressed object specifier, or nil
    /// when the specifier is addressed by name or another form.
    var elementPositionIndex: Int32? {
        guard forKeyword(fourCharCode("form"))?.enumCodeValue == fourCharCode("indx") else {
            return nil
        }
        return forKeyword(fourCharCode("seld"))?.int32Value
    }

    /// Unpacks an Apple event list descriptor (or a single object specifier) into Swift descriptors.
    var listItems: [NSAppleEventDescriptor] {
        if descriptorType == fourCharCode("list") {
            guard numberOfItems > 0 else { return [] }
            return (1...numberOfItems).compactMap { atIndex($0) }
        }
        if descriptorType == fourCharCode("obj ") {
            return [self]
        }
        return []
    }
}

/// Thread-safe one-way cancellation flag shared between a Swift task or main-actor
/// caller and a queued job on `AppleEventThread`.
final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    func cancel() {
        lock.withLock { cancelled = true }
    }
}

/// One long-lived thread for sending Apple events. A send waits for its
/// answer, so it must stay off the main thread; a thread of its own (not
/// the shared pool) keeps the sends in order and on one reply port.
final class AppleEventThread: @unchecked Sendable {
    private let condition = NSCondition()
    private var jobs: [() -> Void] = []

    init(name: String) {
        let thread = Thread { [self] in run() }
        thread.name = name
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    private func run() {
        while true {
            condition.lock()
            while jobs.isEmpty { condition.wait() }
            let job = jobs.removeFirst()
            condition.unlock()
            autoreleasepool { job() }
        }
    }

    func perform<Value: Sendable>(
        isCancelled: (@Sendable () -> Bool)? = nil,
        _ work: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        if Task.isCancelled || isCancelled?() == true {
            throw CancellationError()
        }
        let flag = CancellationFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                condition.lock()
                if flag.isCancelled || Task.isCancelled || isCancelled?() == true {
                    condition.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                jobs.append {
                    if flag.isCancelled || isCancelled?() == true {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    continuation.resume(with: Result { try work() })
                }
                condition.signal()
                condition.unlock()
            }
        } onCancel: {
            flag.cancel()
        }
    }
}
