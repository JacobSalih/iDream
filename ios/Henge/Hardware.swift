import SwiftUI
import UIKit
import GameController

/// What this device is, for what the app says and suggests.
enum Device {
    static let isPad = UIDevice.current.userInterfaceIdiom == .pad
    static let name = isPad ? "iPad" : "iPhone"

    /// A Mac's screen that fills this device on its side: 1920 wide, as tall as the shape asks. iPads and
    /// squarer phones (iPhone Duo, about 1.46:1) would get bars above and below at 16:9. Phones wider
    /// than 16:9 come out at 1920×1080, as before.
    static var fittingScreen: (width: Int, height: Int) {
        let size = UIScreen.main.bounds.size
        let shape = max(size.width, size.height) / max(min(size.width, size.height), 1)
        return (1920, min(max(Int((1920 / shape / 8).rounded()) * 8, 1080), 1440))
    }

    /// Preserve the iPad's shape while reducing the virtual GPU's pixel work.
    static var performanceScreen: (width: Int, height: Int) {
        let fit = fittingScreen
        return (1600, Int((Double(fit.height) * 5 / 6 / 8).rounded()) * 8)
    }

    /// The panel itself, on its side: every physical pixel, and its real size in mm so that macOS
    /// sees a Retina density and draws at 2x (looks like half the pixels, sharp as the iPad's own UI).
    /// Every iPad with an M chip is 264 ppi.
    static var retinaScreen: (width: Int, height: Int) {
        let n = UIScreen.main.nativeBounds.size
        return (Int(max(n.width, n.height)) / 8 * 8, Int(min(n.width, n.height)) / 8 * 8)
    }
    static var retinaMM: (width: Int, height: Int) {
        let s = retinaScreen
        return (Int((Double(s.width) / 264 * 25.4).rounded()), Int((Double(s.height) / 264 * 25.4).rounded()))
    }

    /// Physical RAM of this iPad/iPhone rounded to nearest GB.
    static var physicalMemoryGB: Int {
        Int((ProcessInfo.processInfo.physicalMemory + (512 << 20)) >> 30)
    }

    static var memoryBudget: GuestRAMBudget {
        GuestRAMBudget(
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
            jitCacheMB: JITBootstrap.jitBytes >> 20
        )
    }

    /// Host adaptation follows the user's full-RAM policy; warnings do not cap it.
    static var adaptiveGuestRAMMB: Int { memoryBudget.allPhysicalRAMMB }

    /// Legacy callers use whole GB; new controls preserve the detected MB value.
    static var suggestedRAMGB: Int {
        adaptiveGuestRAMMB / 1024
    }

    /// The choices for a Mac's memory, in GB.
    static let memoryChoices = 1...16
    static let memoryChoicesMB = GuestRAMBudget.portableRAMRange

    /// Maximum virtual CPU count supported by the Henge VM engine (`HV_MAX_CPUS`).
    static let maxEngineCPUs = 8

    /// Maximum assignable CPU count on this host device.
    static var maxCPUCount: Int {
        max(1, min(maxEngineCPUs, ProcessInfo.processInfo.activeProcessorCount))
    }

    static var maxSafeCPUs: Int {
        max(1, min(6, ProcessInfo.processInfo.activeProcessorCount - 1))
    }

    static var quickRAMChoicesGB: [Int] {
        let choices = physicalMemoryGB >= 14 ? [4, 6, 8, 12]
            : physicalMemoryGB >= 10 ? [4, 6, 8]
            : physicalMemoryGB >= 7 ? [2, 4, 6]
            : [2, 3, 4]
        return choices.filter { memoryChoices.contains($0) }
    }

    static var quickCPUChoices: [Int] {
        [2, 4, 6, 8].filter { $0 <= maxCPUCount }
    }

    static var maxDisplayRefreshHz: Int {
        let maxFPS = UIScreen.main.maximumFramesPerSecond
        return maxFPS >= 100 ? 120 : 60
    }

    /// Compatibility for whole-GB controls. Advice never changes the configured RAM.
    static func memoryNote(_ gb: Int) -> String? {
        guard memoryChoices.contains(gb) else { return "Invalid memory setting; currently 1–16 GB is supported." }
        return memoryBudget.notice(for: gb * 1024)?.text
    }

    /// The virtual CPU offers Armv8.5 instructions (core/sysreg.c), and macOS uses them. They run as
    /// they are, so the chip needs them too: A14, M1 and later, which is iPhone13,x and iPad13,x up.
    static let chipTooOld: Bool = {
        let model = HengeLog.deviceModel
        guard model.hasPrefix("iPhone") || model.hasPrefix("iPad"),
              let major = Int(model.drop { !$0.isNumber }.prefix { $0.isNumber }) else { return false }
        return major < 13
    }()

    static var chipTooOldText: String {
        L10n.format("This %@ cannot run macOS. iDream requires an A14, M1, or newer chip.", name)
    }

    /// What this device is called and the chip it has, for a Mac that reports its host
    /// (MacSettingsView → About This Mac). The table and the icon-snapping live in
    /// DeviceIdentity.swift (pure Foundation, so the Mac tests can compile it).
    static var modelIdentifier: String { HengeLog.deviceModel }
    static var marketingName: String { DeviceIdentity.name(modelIdentifier) }
    static var chipName: String? { DeviceIdentity.chip(modelIdentifier) }

    /// The model identifier to report for a matching icon: the real one when the guest
    /// macOS knows it, else the newest equivalent it recognises (see DeviceIdentity).
    static func snappedModelIdentifier(forOS osName: String?) -> String {
        DeviceIdentity.snappedIdentifier(modelIdentifier, forOS: osName)
    }
}

/// A keyboard attached to the device. iOS reports each key going down and coming up by its HID usage,
/// which is what the Mac's USB keyboard sends, so every key and modifier goes straight across.
enum HardwareKeys {
    private static var held: Set<UInt8> = []
    private static var lastKey: CFTimeInterval = 0

    /// With the on-screen keyboard's view holding the keyboard, iOS may also offer a hardware key as
    /// text, and again as it repeats. The Mac has the key already, and repeats it itself.
    static var keyJustPressed: Bool {
        held.contains { $0 < 0xe0 } || CACurrentMediaTime() - lastKey < 0.1
    }

    /// Sends the presses that are keys, and returns the rest.
    static func send(_ presses: Set<UIPress>, down: Bool) -> Set<UIPress> {
        var rest = Set<UIPress>()
        // A chord can arrive in one unordered Set. Press modifiers first and
        // release them last so the guest sees the intended shortcut.
        let ordered = presses.sorted { a, b in
            let aCode = a.key?.keyCode.rawValue ?? 0
            let bCode = b.key?.keyCode.rawValue ?? 0
            let aModifier = (0xe0...0xe7).contains(aCode)
            let bModifier = (0xe0...0xe7).contains(bCode)
            if aModifier != bModifier { return down ? aModifier : !aModifier }
            return aCode < bCode
        }
        for press in ordered {
            guard let raw = press.key?.keyCode.rawValue, raw >= 0x04, raw <= 0xe7 else {
                rest.insert(press)
                continue
            }
            let usage = UInt8(raw)
            henge_vm_key_hid(usage, down ? 1 : 0)
            if usage < 0xe0 { lastKey = CACurrentMediaTime() }
            if down {
                held.insert(usage)
            } else {
                held.remove(usage)
                if usage < 0xe0 { StickyKeys.shared.releaseAll() } // one key after a tap on ⌃, ⌥ or ⌘
            }
        }
        return rest
    }

    /// iPadOS can keep a key's release when it takes over, as it does for ⌘-Tab: the Mac must not
    /// go on thinking the key is down.
    static func releaseAll() {
        for usage in held { henge_vm_key_hid(usage, 0) }
        held.removeAll()
    }
}

/// Asks iPadOS to hand the pointer over, so a trackpad or mouse drives only the Mac's pointer. It does
/// that only for an app filling the screen. SwiftUI has no way to ask, so the answer is added to the
/// class of the window's root view controller, which is who iPadOS asks.
enum PointerLock {
    private static var wanted = false
    private static var patched: Set<ObjectIdentifier> = []

    static func set(_ on: Bool) {
        wanted = on
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        for window in windows {
            guard let root = window.rootViewController else { continue }
            let kind: AnyClass = type(of: root)
            if patched.insert(ObjectIdentifier(kind)).inserted {
                let answer: @convention(block) (UIViewController) -> Bool = { _ in wanted }
                class_replaceMethod(kind, #selector(getter: UIViewController.prefersPointerLocked), imp_implementationWithBlock(answer), "B@:")
            }
            root.setNeedsUpdateOfPrefersPointerLocked()
        }
    }

    /// iPadOS only locks the pointer to an app that fills the screen: in a window (Stage Manager, or iPadOS 26's windows)
    /// the request is ignored and the system pointer stays separate from the Mac's (#18). An iPhone never locks it, and
    /// its apps are always full screen, so the hint is for iPad only.
    static var refused: Bool {
        guard Device.isPad, wanted, GCMouse.current != nil else { return false }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.filter { $0.activationState == .foregroundActive }
        return !scenes.isEmpty && !scenes.contains { $0.pointerLockState?.isLocked == true }
    }
}

/// A Magic Keyboard's trackpad or a mouse, while a Mac is running. GameController gives the raw motion,
/// which macOS then accelerates as it would for its own mouse.
final class HardwareMouse {
    static let shared = HardwareMouse()
    static let traceInput = ProcessInfo.processInfo.environment["HV_INPUT_LOG"] != nil
    static let speedKey = "henge.mouse.speed"
    static let reverseKey = "henge.mouse.reverse"
    static let scrollSpeedKey = "henge.mouse.scrollSpeed"

    private struct PendingMove {
        let time: CFTimeInterval
        let dx: Float
        let dy: Float
    }

    private struct SentMove {
        let time: CFTimeInterval
        let dx: Int32
        let dy: Int32
    }

    private var session = PhysicalMouseSession()
    private var observers: [NSObjectProtocol] = []
    private var mice: [GCMouse] = []
    private var buttons = PhysicalMouseButtons(swapsRightAndMiddle: false)
    private var buttonsLogged = 0
    private var restX: Float = 0, restY: Float = 0
    private var smoothX: Float = 0, smoothY: Float = 0
    private var speed: Float = 1
    private var scrollsLogged = 0 // the first few, to see what a device's raw values look like
    private var lastScrollX: Float = 0, lastScrollY: Float = 0
    private var scrollRestX: Float = 0, scrollRestY: Float = 0
    private var lastScrollTime: CFTimeInterval = 0
    private var lastMoveTime: CFTimeInterval = 0
    private var lastButtonDownTime: CFTimeInterval = 0
    private var lastButtonUpTime: CFTimeInterval = 0
    private var activeButtons: Set<Int32> = []
    private var dragTravelWhilePressed: Float = 0
    private var postClickTravel: Float = 0
    private var suppressedDuplicateLeft = false
    private var pendingMoves: [PendingMove] = []
    private var recentSentMoves: [SentMove] = []
    private var drainTimer: Timer?
    private var pendingReleaseTimers: [Int32: Timer] = [:]

    func start(scrollSpeed: Double) {
        guard session.start(scrollSpeed: scrollSpeed) else { return }
        let defaults = UserDefaults.standard
        speed = defaults.object(forKey: Self.speedKey) == nil ? 1 : Float(defaults.double(forKey: Self.speedKey))
        releaseButtons()
        let swapButtons = defaults.bool(forKey: PhysicalMouseButtons.swapKey)
        buttons = PhysicalMouseButtons(swapsRightAndMiddle: swapButtons)
        buttonsLogged = 0
        HengeLog.log("input", "physical mouse: swap right/middle \(swapButtons ? "on" : "off")")
        lastScrollX = 0
        lastScrollY = 0
        scrollRestX = 0
        scrollRestY = 0
        lastScrollTime = 0
        lastMoveTime = 0
        lastButtonDownTime = 0
        lastButtonUpTime = 0
        activeButtons.removeAll()
        dragTravelWhilePressed = 0
        postClickTravel = 0
        suppressedDuplicateLeft = false
        discardPendingMoves()
        GCMouse.mice().forEach(attach)
        observers.append(NotificationCenter.default.addObserver(forName: .GCMouseDidConnect, object: nil, queue: .main) { [weak self] note in
            if let mouse = note.object as? GCMouse { self?.attach(mouse) }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .GCMouseDidDisconnect, object: nil, queue: .main) { [weak self] note in
            guard let self, let mouse = note.object as? GCMouse else { return }
            self.releaseButtons()
            self.mice.removeAll { $0 === mouse }
        })
        observers.append(NotificationCenter.default.addObserver(forName: UIPointerLockState.didChangeNotification, object: nil, queue: .main) { note in
            // The scene comes in the user info: the notification's object isn't it.
            let scene = note.userInfo?[UIPointerLockState.sceneUserInfoKey] as? UIScene
            let locked = scene?.pointerLockState?.isLocked ?? false
            HengeLog.log("input", "pointer lock: \(locked ? "on" : "off")")
        })
        PointerLock.set(true)
    }

    func stop() {
        guard session.stop() else { return }
        PointerLock.set(false)
        discardPendingMoves()
        releaseButtons()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        for mouse in mice {
            guard let input = mouse.mouseInput else { continue }
            input.mouseMovedHandler = nil
            input.leftButton.pressedChangedHandler = nil
            input.rightButton?.pressedChangedHandler = nil
            input.middleButton?.pressedChangedHandler = nil
            input.scroll.valueChangedHandler = nil
        }
        mice.removeAll()
    }

    func updateScrollSpeed(_ value: Double) {
        session.updateScrollSpeed(value)
        scrollRestX = 0
        scrollRestY = 0
    }

    func releaseButtons() {
        for timer in pendingReleaseTimers.values { timer.invalidate() }
        pendingReleaseTimers.removeAll()
        activeButtons.removeAll()
        dragTravelWhilePressed = 0
        suppressedDuplicateLeft = false
        for button in buttons.releaseAll() { henge_vm_mouse_button(button, 0) }
    }

    func discardPendingMoves() {
        drainTimer?.invalidate()
        drainTimer = nil
        pendingMoves.removeAll(keepingCapacity: true)
        restX = 0
        restY = 0
        smoothX = 0
        smoothY = 0
    }

    private func commitDelta(_ dx: Float, _ dy: Float, now: CFTimeInterval) {
        // Velocity-adaptive EMA + perpendicular micro-wobble damping so straight swipes
        // stay straight without waves while fast sweeps stop immediately without float.
        let mag = hypot(dx, dy)
        let alpha: Float = mag >= 10.0 ? 0.72 : 0.42
        smoothX = smoothX * (1.0 - alpha) + dx * alpha
        smoothY = smoothY * (1.0 - alpha) + dy * alpha

        var fx = smoothX
        var fy = smoothY
        if abs(fy) > 2.8 * abs(fx) && abs(fx) < 1.25 {
            fx *= 0.18
        } else if abs(fx) > 2.8 * abs(fy) && abs(fy) < 1.25 {
            fy *= 0.18
        }

        let effectiveSpeed = speed * 0.84
        restX += fx * effectiveSpeed
        restY -= fy * effectiveSpeed
        let x = restX.rounded(), y = restY.rounded()
        guard x != 0 || y != 0 else { return }
        restX -= x
        restY -= y
        let ix = Int32(x)
        let iy = Int32(y)
        recentSentMoves.append(SentMove(time: now, dx: ix, dy: iy))
        recentSentMoves.removeAll { (now - $0.time) > 0.11 }
        henge_vm_mouse_move(ix, iy)
    }

    private func drainPendingMoves(flushAll: Bool, now: CFTimeInterval = CACurrentMediaTime()) {
        drainTimer?.invalidate()
        drainTimer = nil

        guard !pendingMoves.isEmpty else { return }
        let holdWindow: CFTimeInterval = 0.045
        var sumX: Float = 0
        var sumY: Float = 0
        var consumed = 0

        for item in pendingMoves {
            if flushAll || (now - item.time) >= holdWindow {
                sumX += item.dx
                sumY += item.dy
                consumed += 1
            } else {
                break
            }
        }

        if consumed > 0 {
            pendingMoves.removeFirst(consumed)
            commitDelta(sumX, sumY, now: now)
        }

        if let next = pendingMoves.first {
            let delay = max(0.002, holdWindow - (now - next.time))
            let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
                self?.drainPendingMoves(flushAll: false)
            }
            RunLoop.main.add(timer, forMode: .common)
            drainTimer = timer
        }
    }

    private func attach(_ mouse: GCMouse) {
        guard let input = mouse.mouseInput, !mice.contains(where: { $0 === mouse }) else { return }
        mice.append(mouse)
        // Serialize GameController callbacks with session and SwiftUI settings changes.
        mouse.handlerQueue = .main
        HengeLog.log("input", "mouse: \(mouse.vendorName ?? "?"), right button \(input.rightButton != nil), middle \(input.middleButton != nil)")
        input.mouseMovedHandler = { [weak self] _, dx, dy in self?.moved(dx, dy) }
        input.leftButton.pressedChangedHandler = { [weak self] _, _, pressed in self?.button(0, pressed) }
        input.rightButton?.pressedChangedHandler = { [weak self] _, _, pressed in self?.button(1, pressed) }
        input.middleButton?.pressedChangedHandler = { [weak self] _, _, pressed in self?.button(2, pressed) }
        input.scroll.valueChangedHandler = { [weak self] _, xValue, yValue in self?.scrolled(xValue, yValue) }
    }

    /// GameController's Y runs upward. What doesn't make a whole step yet waits for the next move.
    private func moved(_ dx: Float, _ dy: Float) {
        let now = CACurrentMediaTime()
        let dist = hypot(dx, dy)

        if now - lastMoveTime > 0.085 {
            smoothX = dx
            smoothY = dy
        }
        lastMoveTime = now

        // Suppress press-down roll during the first 190ms of a click unless clearly dragging.
        if !activeButtons.isEmpty {
            discardPendingMoves()
            dragTravelWhilePressed += dist
            if dragTravelWhilePressed < 16.0 && (now - lastButtonDownTime) < 0.19 {
                return
            }
            commitDelta(dx, dy, now: now)
            return
        }

        postClickTravel += dist

        // Freeze cursor for 140ms after button up against small finger lift/re-tap jitter (double-clicks).
        if now - lastButtonUpTime < 0.14 && dist < 14.0 {
            return
        }

        // Unconditional 45ms FIFO delay line for aiming/clicking; fast swipes (>=22 units) flush immediately.
        pendingMoves.append(PendingMove(time: now, dx: dx, dy: dy))
        var queuedX: Float = 0
        var queuedY: Float = 0
        for m in pendingMoves {
            queuedX += m.dx
            queuedY += m.dy
        }
        if hypot(queuedX, queuedY) >= 22.0 {
            drainPendingMoves(flushAll: true, now: now)
        } else {
            drainPendingMoves(flushAll: false, now: now)
        }
    }

    private func button(_ physicalButton: Int32, _ pressed: Bool) {
        guard let guestButton = buttons.event(physicalButton, pressed: pressed) else { return }
        let now = CACurrentMediaTime()
        if Self.traceInput && buttonsLogged < 32 {
            buttonsLogged += 1
            HengeLog.log("input", "physical mouse button: raw=\(physicalButton) guest=\(guestButton) \(pressed ? "down" : "up")")
        }
        if pressed {
            // Suppress duplicate tap-click emitted by iPadOS within 95ms of a physical Magic Keyboard trackpad click.
            if guestButton == 0 && (pendingReleaseTimers[0] != nil || ((now - lastButtonUpTime) < 0.095 && postClickTravel < 10.0)) {
                suppressedDuplicateLeft = true
                return
            }
            discardPendingMoves()

            // Snap back small pre-click finger squish (<= 14px in last 95ms) right before clicking.
            var undoX: Int32 = 0
            var undoY: Int32 = 0
            for item in recentSentMoves where (now - item.time) <= 0.095 {
                undoX += item.dx
                undoY += item.dy
            }
            recentSentMoves.removeAll(keepingCapacity: true)
            if (undoX != 0 || undoY != 0) && hypot(Float(undoX), Float(undoY)) <= 14.0 {
                henge_vm_mouse_move(-undoX, -undoY)
            }

            if let timer = pendingReleaseTimers.removeValue(forKey: guestButton) {
                timer.invalidate()
                henge_vm_mouse_button(guestButton, 0)
            }
            activeButtons.insert(guestButton)
            dragTravelWhilePressed = 0
            lastButtonDownTime = now
            henge_vm_mouse_button(guestButton, 1)
        } else {
            if guestButton == 0 && suppressedDuplicateLeft {
                suppressedDuplicateLeft = false
                return
            }
            activeButtons.remove(guestButton)
            lastButtonUpTime = now
            postClickTravel = 0
            discardPendingMoves()
            recentSentMoves.removeAll(keepingCapacity: true)
            let elapsed = now - lastButtonDownTime
            let minPulse: CFTimeInterval = 0.018
            if elapsed < minPulse {
                pendingReleaseTimers[guestButton]?.invalidate()
                let timer = Timer(timeInterval: minPulse - elapsed, repeats: false) { [weak self] _ in
                    guard let self else { return }
                    self.pendingReleaseTimers.removeValue(forKey: guestButton)
                    self.lastButtonUpTime = CACurrentMediaTime()
                    henge_vm_mouse_button(guestButton, 0)
                    StickyKeys.shared.releaseAll()
                }
                RunLoop.main.add(timer, forMode: .common)
                pendingReleaseTimers[guestButton] = timer
            } else {
                henge_vm_mouse_button(guestButton, 0)
                StickyKeys.shared.releaseAll()
            }
        }
    }

    /// `GCMouseInput.scroll` reports `(dpad, xValue, yValue)` where `xValue` is horizontal and
    /// `yValue` is vertical. `henge_vm_mouse_scroll(dx, dy)` forwards both axes over USB HID.
    private func scrolled(_ xValue: Float, _ yValue: Float) {
        guard xValue.isFinite, yValue.isFinite else { return }

        let xChanged = xValue != lastScrollX
        let yChanged = yValue != lastScrollY
        lastScrollX = xValue
        lastScrollY = yValue

        let now = CACurrentMediaTime()
        if now - lastScrollTime > 0.15 {
            scrollRestX = 0
            scrollRestY = 0
        }
        lastScrollTime = now

        let mostlyVertical = abs(yValue) > 2.0 * abs(xValue)
        let mostlyHorizontal = abs(xValue) > 2.0 * abs(yValue)

        let rawX = xChanged && !mostlyVertical ? xValue : 0
        let rawY = yChanged && !mostlyHorizontal ? yValue : 0

        let natural = UserDefaults.standard.bool(forKey: Self.reverseKey)
        let way: Float = natural ? -1 : 1
        let gain = 1.2 * session.scrollScale

        let horizontal = accumulateWheel(raw: rawX * way * gain, remainder: &scrollRestX)
        let vertical = accumulateWheel(raw: rawY * way * gain, remainder: &scrollRestY)

        if Self.traceInput && scrollsLogged < 24 {
            scrollsLogged += 1
            HengeLog.log("input", "scroll raw: x=\(xValue), y=\(yValue); units: dx=\(horizontal), dy=\(vertical)")
        }
        if horizontal != 0 || vertical != 0 {
            henge_vm_mouse_scroll(horizontal, vertical)
        }
    }

    private func accumulateWheel(raw: Float, remainder: inout Float) -> Int32 {
        guard raw != 0 else { return 0 }
        if remainder * raw < 0 {
            remainder = 0
        }
        remainder += raw
        let whole = remainder.rounded(.towardZero)
        guard whole != 0 else { return 0 }
        remainder -= whole
        return max(-8, min(8, Int32(whole)))
    }
}
