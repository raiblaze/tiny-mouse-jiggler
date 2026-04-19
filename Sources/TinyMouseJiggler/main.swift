import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import IOKit
import IOKit.hidsystem

private let hotKeySignature = fourCharacterCode("TMJG")
private let hotKeyIdentifier: UInt32 = 1
private let hotKeyPressedNotification = Notification.Name("TinyMouseJigglerHotKeyPressed")
private let syntheticMouseEventMarker: Int64 = 0x544D4A47
private let accessibilityPromptOptionKey = "AXTrustedCheckOptionPrompt"

private func fourCharacterCode(_ value: String) -> OSType {
    value.utf8.reduce(0) { ($0 << 8) + OSType($1) }
}

@main
@MainActor
final class TinyMouseJigglerApp: NSObject, NSApplicationDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let jiggler = MouseJiggler()
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var isEnabled = false {
        didSet {
            jiggler.isEnabled = isEnabled
            rebuildMenu()
        }
    }

    static func main() {
        let app = NSApplication.shared
        let delegate = TinyMouseJigglerApp()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(toggleEnabled),
            name: hotKeyPressedNotification,
            object: nil
        )
        configureStatusItem()
        registerHotKey()
        requestAccessibilityPermissionIfNeeded()
        requestHIDPostPermissionIfNeeded()
        isEnabled = true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
    }

    private func configureStatusItem() {
        if let button = statusItem.button {
            if let image = NSImage(systemSymbolName: "cursorarrow.motionlines", accessibilityDescription: "Tiny Mouse Jiggler") {
                image.isTemplate = true
                button.image = image
            } else {
                button.title = "TMJ"
            }
        }

        rebuildMenu()
    }

    @objc private func toggleEnabled() {
        isEnabled.toggle()
    }

    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        let stateText = isEnabled ? "On" : "Off"

        let status = NSMenuItem(title: "Tiny Mouse Jiggler: \(stateText)", action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)

        let toggle = NSMenuItem(title: isEnabled ? "Turn Off" : "Turn On", action: #selector(toggleEnabled), keyEquivalent: "")
        toggle.target = self
        menu.addItem(toggle)

        let shortcut = NSMenuItem(title: "Shortcut: Control Option Command J", action: nil, keyEquivalent: "")
        shortcut.isEnabled = false
        menu.addItem(shortcut)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        statusItem.menu = menu
    }

    private func registerHotKey() {
        let hotKeyID = EventHotKeyID(signature: hotKeySignature, id: hotKeyIdentifier)
        let modifiers = UInt32(cmdKey | optionKey | controlKey)
        let keyCode = UInt32(kVK_ANSI_J)

        let registerStatus = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )

        guard registerStatus == noErr else {
            showHotKeyRegistrationWarning(registerStatus)
            return
        }

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let handler: EventHandlerUPP = { _, event, userData in
            guard let event else {
                return noErr
            }

            var receivedHotKeyID = EventHotKeyID()
            let error = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &receivedHotKeyID
            )

            guard error == noErr,
                  receivedHotKeyID.signature == hotKeySignature,
                  receivedHotKeyID.id == hotKeyIdentifier else {
                return noErr
            }

            DispatchQueue.main.async {
                NotificationCenter.default.post(name: hotKeyPressedNotification, object: nil)
            }

            return noErr
        }

        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            handler,
            1,
            &eventType,
            nil,
            &eventHandlerRef
        )

        if installStatus != noErr {
            showHotKeyRegistrationWarning(installStatus)
        }
    }

    private func showHotKeyRegistrationWarning(_ status: OSStatus) {
        let alert = NSAlert()
        alert.messageText = "Keyboard shortcut unavailable"
        alert.informativeText = "Control Option Command J could not be registered. Another app may already use it. Status: \(status)"
        alert.alertStyle = .warning
        alert.runModal()
    }

    private func requestAccessibilityPermissionIfNeeded() {
        guard !AXIsProcessTrusted() else {
            return
        }

        let options = [accessibilityPromptOptionKey: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
    }

    private func requestHIDPostPermissionIfNeeded() {
        guard IOHIDCheckAccess(kIOHIDRequestTypePostEvent) != kIOHIDAccessTypeGranted else {
            return
        }

        IOHIDRequestAccess(kIOHIDRequestTypePostEvent)
    }
}

@MainActor
private final class MouseJiggler: NSObject {
    var isEnabled = false {
        didSet {
            if isEnabled {
                resetIdleTracking(at: currentMouseLocation())
            }
        }
    }

    private let idleDelay: TimeInterval = 3
    private let tickInterval: TimeInterval = 1.0 / 60.0
    private let movementRadius: CGFloat = 5
    private let movementTolerance: CGFloat = 2
    private let eventSource = MouseJiggler.makeEventSource()
    private let hidEventPoster = HIDMouseEventPoster()
    private var timer: Timer?
    private var lastUserMouseLocation = CGPoint.zero
    private var lastHumanInputDate = Date()
    private var lastSyntheticMouseLocation: CGPoint?
    private var step = 0

    override init() {
        super.init()
        lastUserMouseLocation = currentMouseLocation()
        timer = Timer.scheduledTimer(timeInterval: tickInterval, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(timer!, forMode: .common)
    }

    @objc private func tick() {
        guard isEnabled else {
            return
        }

        let currentLocation = currentMouseLocation()

        if secondsSinceLastHumanPointerAction() < idleDelay {
            resetIdleTracking(at: currentLocation)
            return
        }

        if isHumanMouseMove(currentLocation) {
            resetIdleTracking(at: currentLocation)
            return
        }

        guard Date().timeIntervalSince(lastHumanInputDate) >= idleDelay else {
            return
        }

        moveMouseInTinyCircle(around: lastUserMouseLocation)
    }

    private func moveMouseInTinyCircle(around center: CGPoint) {
        let pointsPerCircle = 120
        let angle = (CGFloat(step % pointsPerCircle) / CGFloat(pointsPerCircle)) * 2 * .pi
        let offset = CGPoint(
            x: cos(angle) * movementRadius,
            y: sin(angle) * movementRadius
        )
        step += 1

        let previousLocation = currentMouseLocation()
        let target = CGPoint(
            x: (center.x + offset.x).rounded(),
            y: (center.y + offset.y).rounded()
        )
        let delta = CGPoint(x: target.x - previousLocation.x, y: target.y - previousLocation.y)
        guard let event = CGEvent(
            mouseEventSource: eventSource,
            mouseType: .mouseMoved,
            mouseCursorPosition: target,
            mouseButton: .left
        ) else {
            return
        }

        event.setIntegerValueField(.eventSourceUserData, value: syntheticMouseEventMarker)
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(delta.x.rounded()))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(delta.y.rounded()))
        lastSyntheticMouseLocation = target

        if hidEventPoster.postMouseMoved(to: target, delta: delta) {
            CGWarpMouseCursorPosition(target)
            CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
        } else {
            event.post(tap: .cghidEventTap)
            CGWarpMouseCursorPosition(target)
            CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
        }
    }

    private func secondsSinceLastHumanPointerAction() -> TimeInterval {
        let eventTypes: [CGEventType] = [
            .leftMouseDragged,
            .rightMouseDragged,
            .otherMouseDragged,
            .scrollWheel,
            .leftMouseDown,
            .rightMouseDown,
            .otherMouseDown
        ]

        return eventTypes
            .map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }
            .min() ?? .greatestFiniteMagnitude
    }

    private func resetIdleTracking(at location: CGPoint) {
        lastUserMouseLocation = location
        lastHumanInputDate = Date()
        lastSyntheticMouseLocation = nil
        step = 0
    }

    private func isHumanMouseMove(_ location: CGPoint) -> Bool {
        if let syntheticLocation = lastSyntheticMouseLocation,
           distance(from: location, to: syntheticLocation) <= movementTolerance {
            return false
        }

        return distance(from: location, to: lastUserMouseLocation) > movementTolerance
    }

    private func distance(from first: CGPoint, to second: CGPoint) -> CGFloat {
        hypot(first.x - second.x, first.y - second.y)
    }

    private func currentMouseLocation() -> CGPoint {
        CGEvent(source: eventSource)?.location ?? lastUserMouseLocation
    }

    private static func makeEventSource() -> CGEventSource {
        if let source = CGEventSource(stateID: .hidSystemState) {
            source.userData = syntheticMouseEventMarker
            return source
        }

        guard let source = CGEventSource(stateID: .combinedSessionState) else {
            fatalError("Unable to create a Core Graphics event source.")
        }

        source.userData = syntheticMouseEventMarker
        return source
    }
}

private final class HIDMouseEventPoster {
    private var connection = io_connect_t()

    init() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        guard service != 0 else {
            return
        }

        defer {
            IOObjectRelease(service)
        }

        let result = IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connection)
        if result != KERN_SUCCESS {
            connection = 0
        }
    }

    deinit {
        if connection != 0 {
            IOServiceClose(connection)
        }
    }

    func postMouseMoved(to location: CGPoint, delta: CGPoint) -> Bool {
        guard connection != 0 else {
            return false
        }

        var eventData = NXEventData()
        eventData.mouseMove.dx = Int32(clampedToInt16(delta.x))
        eventData.mouseMove.dy = Int32(clampedToInt16(delta.y))

        let hidLocation = IOGPoint(
            x: clampedToInt16(location.x),
            y: clampedToInt16(location.y)
        )

        let result = IOHIDPostEvent(
            connection,
            UInt32(NX_MOUSEMOVED),
            hidLocation,
            &eventData,
            UInt32(MemoryLayout<NXEventData>.size),
            0,
            UInt32(kIOHIDSetCursorPosition)
        )

        return result == KERN_SUCCESS
    }

    private func clampedToInt16(_ value: CGFloat) -> Int16 {
        let rounded = value.rounded()
        return Int16(min(max(rounded, CGFloat(Int16.min)), CGFloat(Int16.max)))
    }
}
