import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import Security
import os

/// Selected text through Accessibility: reads attributes of the one element that has the keyboard, and sets only its
/// selection and its selected text. No key is sent, nothing is copied, no other element is looked at.
///
/// Every question has its own short timeout. Call it off the main thread, apart from `focused(in:)`.
public struct SystemSelectionAccess: SelectionAccess {
    /// For the one question asked while the shortcut is still being handled.
    static let focusTimeout: Float = 0.1
    static let timeout: Float = 0.5

    /// Where a running app lies, and whether secure keyboard entry is on. Checks put their own in place.
    private let place: @Sendable (pid_t) -> URL?, secureInput: @Sendable () -> Bool

    public init(place: @escaping @Sendable (pid_t) -> URL? = { NSRunningApplication(processIdentifier: $0)?.bundleURL },
                secureInput: @escaping @Sendable () -> Bool = { IsSecureEventInputEnabled() }) {
        self.place = place; self.secureInput = secureInput
    }

    public var isAllowed: Bool { AXIsProcessTrusted() }
    public var isSecureInput: Bool { secureInput() }

    public func isRunning(_ app: FrontApp) -> Bool {
        guard app.pid != getpid(), let running = NSRunningApplication(processIdentifier: app.pid), !running.isTerminated else { return false }
        return running.bundleIdentifier == app.bundleID
    }

    public func focused(in app: FrontApp) -> SelectionHandle? {
        let element = AXUIElementCreateApplication(app.pid)
        guard let value = element.value(kAXFocusedUIElementAttribute, Self.focusTimeout), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return SelectionHandle(AnyHashable(value as! AXUIElement))
    }

    public func field(_ element: SelectionHandle) -> SelectionField? {
        guard let element = Self.element(element), let role = element.value(kAXRoleAttribute) as? String else { return nil }
        let names = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute].compactMap { element.value($0) as? String }
        return SelectionField(role: role, subrole: element.value(kAXSubroleAttribute) as? String, names: names,
                              isProtected: element.value("AXContainsProtectedContent") as? Bool == true)
    }

    public func selectedRange(in element: SelectionHandle) -> NSRange? {
        guard let value = Self.element(element)?.value(kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    public func length(of element: SelectionHandle) -> Int? { Self.element(element)?.value(kAXNumberOfCharactersAttribute) as? Int }

    /// A web page has no numbered places, only markers. So its text can be read, and Replace is not offered there.
    public func selectedText(in element: SelectionHandle) -> String? {
        guard let element = Self.element(element) else { return nil }
        return (element.value(kAXSelectedTextAttribute)
            ?? element.value("AXSelectedTextMarkerRange").flatMap { element.value("AXStringForTextMarkerRange", for: $0) }) as? String
    }

    public func text(in range: NSRange, of element: SelectionHandle) -> String? {
        Self.element(element)?.value(kAXStringForRangeParameterizedAttribute, for: range) as? String
    }

    public func isFormatted(_ range: NSRange, of element: SelectionHandle) -> Bool {
        guard let text = Self.element(element)?.value(kAXAttributedStringForRangeParameterizedAttribute, for: range) as? NSAttributedString else { return false }
        var fonts: Set<NSDictionary> = [], linked = false
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, _, _ in
            fonts.insert((attributes[NSAttributedString.Key("AXFont")] as? NSDictionary) ?? [:])
            linked = linked || attributes[NSAttributedString.Key("AXLink")] != nil
        }
        return linked || fonts.count > 1
    }

    public func takesText(_ element: SelectionHandle) -> Bool { Self.element(element)?.isSettable(kAXSelectedTextAttribute) ?? false }

    public func select(_ range: NSRange, in element: SelectionHandle) -> Bool {
        var range = CFRange(location: range.location, length: range.length)
        guard let element = Self.element(element), let value = AXValueCreate(.cfRange, &range) else { return false }
        return element.set(kAXSelectedTextRangeAttribute, value) == .success
    }

    public func insert(_ text: String, into element: SelectionHandle) -> Bool {
        guard let element = Self.element(element) else { return false }
        return !Self.isRefusal(element.set(kAXSelectedTextAttribute, text as CFString))
    }

    /// Errors after which the text surely stays as it is. A timeout is none: the app may be on its way.
    public static func isRefusal(_ error: AXError) -> Bool {
        [.attributeUnsupported, .illegalArgument, .invalidUIElement, .apiDisabled, .notImplemented].contains(error)
    }

    public func pause() { usleep(80_000) }

    private static func element(_ handle: SelectionHandle) -> AXUIElement? {
        let value = handle.base.base as CFTypeRef
        return CFGetTypeID(value) == AXUIElementGetTypeID() ? (value as! AXUIElement) : nil
    }

    // MARK: What the app says it is

    /// Read once per process: its Info.plist, the kinds of extensions inside, and the names of its entitlements.
    private static let known = OSAllocatedUnfairLock<[String: SelectionRules.Block?]>(initialState: [:])

    public func declares(_ app: FrontApp) -> SelectionRules.Block? {
        guard let url = place(app.pid) else { return nil }
        let key = "\(app.pid) \(url.path)"
        if let known = Self.known.withLock({ $0[key] }) { return known }
        let block = SelectionRules.declared(Self.bundle(url))
        Self.known.withLock { $0[key] = .some(block) }
        return block
    }

    public func signer(_ app: FrontApp) -> String? {
        var code: SecCode?, file: SecStaticCode?, info: CFDictionary?
        func isSigned(_ rule: String) -> Bool {
            var requirement: SecRequirement?
            guard let code, SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
            return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
        }
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: app.pid] as CFDictionary, [], &code) == errSecSuccess, let code else { return nil }
        if isSigned("anchor apple") { return "Apple" }
        // A name in a signature of one's own making says nothing: only certificates Apple gave out count.
        guard isSigned("anchor apple generic"), SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file,
              SecCodeCopySigningInformation(file, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    public static func bundle(_ url: URL) -> SelectionRules.Bundle {
        func info(_ url: URL) -> [String: Any] { CFBundleCopyInfoDictionaryInDirectory(url as CFURL) as? [String: Any] ?? [:] }
        let parts = ["PlugIns", "Extensions"].flatMap { folder in
            (try? FileManager.default.contentsOfDirectory(at: url.appendingPathComponent("Contents/\(folder)"), includingPropertiesForKeys: nil)) ?? []
        }
        let points = parts.filter { $0.pathExtension == "appex" }.compactMap { part in
            let info = info(part)
            return (info["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String
                ?? (info["EXAppExtensionAttributes"] as? [String: Any])?["EXExtensionPointIdentifier"] as? String
        }
        var code: SecStaticCode?, signed: CFDictionary?
        if SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code { SecCodeCopySigningInformation(code, [], &signed) }
        let entitlements = (signed as? [String: Any])?[kSecCodeInfoEntitlementsDict as String] as? [String: Any] ?? [:]
        return SelectionRules.Bundle(info: info(url), extensions: Set(points), entitlements: Set(entitlements.keys))
    }
}

private extension AXUIElement {
    func value(_ attribute: String, _ timeout: Float = SystemSelectionAccess.timeout) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(self, timeout)
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success ? value : nil
    }

    func value(_ attribute: String, for range: NSRange) -> CFTypeRef? {
        var range = CFRange(location: range.location, length: range.length)
        return AXValueCreate(.cfRange, &range).flatMap { value(attribute, for: $0) }
    }

    func value(_ attribute: String, for parameter: CFTypeRef) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(self, SystemSelectionAccess.timeout)
        var value: CFTypeRef?
        return AXUIElementCopyParameterizedAttributeValue(self, attribute as CFString, parameter, &value) == .success ? value : nil
    }

    func isSettable(_ attribute: String) -> Bool {
        AXUIElementSetMessagingTimeout(self, SystemSelectionAccess.timeout)
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(self, attribute as CFString, &settable) == .success && settable.boolValue
    }

    func set(_ attribute: String, _ value: CFTypeRef) -> AXError {
        AXUIElementSetMessagingTimeout(self, 2)
        return AXUIElementSetAttributeValue(self, attribute as CFString, value)
    }
}
