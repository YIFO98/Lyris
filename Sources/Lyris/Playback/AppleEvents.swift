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
        static let objectSpecifier = fourCharCode("obj ")
        static let core = fourCharCode("core")
        static let getData = fourCharCode("getd")
        static let setData = fourCharCode("setd")
        static let countElements = fourCharCode("cnte")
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

    func perform<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            condition.lock()
            jobs.append { continuation.resume(with: Result { try work() }) }
            condition.signal()
            condition.unlock()
        }
    }
}
