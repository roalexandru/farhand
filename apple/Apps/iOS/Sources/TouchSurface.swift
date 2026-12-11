import FarhandClient
import FarhandCore
import GameController
import UIKit

/// Full-screen view: Metal video underneath, raw multi-touch on top fed to the
/// gesture interpreter, plus hardware/soft keyboard input and an iPad trackpad or
/// mouse (absolute pointer, clicks, right-click, scrolling).
final class TouchSurfaceView: UIView, UIKeyInput {
    let model: RemoteSessionModel
    private var link: CADisplayLink?
    /// Button held by each device-pointer "touch" (a trackpad or mouse click).
    private var pointerButtons: [ObjectIdentifier: FHMouseButton] = [:]

    /// The toolbar's keyboard button. With a hardware keyboard attached the view stays
    /// first responder anyway, so typing reaches the Mac without opening anything
    /// (iPadOS shows no soft keyboard while a hardware keyboard is connected).
    var softKeyboardRequested = false {
        didSet { if softKeyboardRequested != oldValue { syncFirstResponder() } }
    }

    init(model: RemoteSessionModel) {
        self.model = model
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        backgroundColor = UIColor(red: 11 / 255, green: 13 / 255, blue: 16 / 255, alpha: 1)
        addSubview(model.videoView)
        model.videoView.isUserInteractionEnabled = false
        // No shortcuts bar over the remote screen while a hardware keyboard is attached.
        inputAssistantItem.leadingBarButtonGroups = []
        inputAssistantItem.trailingBarButtonGroups = []

        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered))
        addGestureRecognizer(hover)
        // Scroll events only (two-finger trackpad, mouse wheel); finger touches stay raw.
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(scrolled))
        scroll.allowedScrollTypesMask = .all
        scroll.allowedTouchTypes = []
        scroll.cancelsTouchesInView = false
        addGestureRecognizer(scroll)

        NotificationCenter.default.addObserver(self, selector: #selector(keyboardsChanged), name: .GCKeyboardDidConnect, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardsChanged), name: .GCKeyboardDidDisconnect, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        model.videoView.frame = bounds
        model.layout(viewSize: bounds.size, backingScale: traitCollection.displayScale)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        syncFirstResponder()
    }

    // MARK: touches

    /// Finger touches only: trackpad and mouse clicks are handled as a device pointer.
    private func activePoints(_ event: UIEvent?) -> [CGPoint] {
        (event?.allTouches ?? []).filter {
            $0.phase != .ended && $0.phase != .cancelled && $0.view === self && $0.type != .indirectPointer
        }.map { $0.location(in: self) }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let pointer = touches.filter { $0.type == .indirectPointer }
        for t in pointer { pointerDown(t, event) }
        if pointer.count < touches.count { feed(event) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let pointer = touches.filter { $0.type == .indirectPointer }
        for t in pointer { model.perform(model.interpreter.pointer(at: t.location(in: self))) }
        if pointer.count < touches.count { feed(event) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let pointer = touches.filter { $0.type == .indirectPointer }
        for t in pointer { pointerUp(t) }
        if pointer.count < touches.count { feed(event) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        let pointer = touches.filter { $0.type == .indirectPointer }
        for t in pointer { pointerUp(t) }
        if pointer.count < touches.count { feed(event) }
    }

    private func feed(_ event: UIEvent?) {
        let t = event?.timestamp ?? CACurrentMediaTime()
        let actions = model.interpreter.touches(activePoints(event), time: t)
        model.perform(actions)
        if model.interpreter.isAnimating { startLink() }
    }

    private func startLink() {
        guard link == nil else { return }
        let l = CADisplayLink(target: self, selector: #selector(step))
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func step(_ l: CADisplayLink) {
        model.perform(model.interpreter.tick(time: l.timestamp))
        if !model.interpreter.isAnimating {
            l.invalidate()
            link = nil
        }
    }

    // MARK: trackpad / mouse

    private func pointerDown(_ t: UITouch, _ event: UIEvent?) {
        let b: FHMouseButton = event?.buttonMask.contains(.secondary) == true ? .right : .left
        pointerButtons[ObjectIdentifier(t)] = b
        model.perform(model.interpreter.pointer(at: t.location(in: self)))
        model.perform(model.interpreter.pointerButton(b, down: true, clickCount: UInt32(t.tapCount)))
    }

    private func pointerUp(_ t: UITouch) {
        guard let b = pointerButtons.removeValue(forKey: ObjectIdentifier(t)) else { return }
        model.perform(model.interpreter.pointerButton(b, down: false, clickCount: UInt32(t.tapCount)))
    }

    @objc private func hovered(_ g: UIHoverGestureRecognizer) {
        guard g.state == .began || g.state == .changed else { return }
        model.perform(model.interpreter.pointer(at: g.location(in: self)))
    }

    @objc private func scrolled(_ g: UIPanGestureRecognizer) {
        let d = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        let delta = CGVector(dx: d.x, dy: d.y)
        let t = CACurrentMediaTime()
        switch g.state {
        case .began:
            model.perform(model.interpreter.pointerScroll(.zero, phase: .began, time: t))
            model.perform(model.interpreter.pointerScroll(delta, phase: .changed, time: t))
        case .changed:
            model.perform(model.interpreter.pointerScroll(delta, phase: .changed, time: t))
        case .ended, .cancelled, .failed:
            let v = g.velocity(in: self)
            model.perform(model.interpreter.pointerScroll(delta, phase: .changed, time: t))
            model.perform(model.interpreter.pointerScroll(.zero, phase: .ended, velocity: CGVector(dx: v.x, dy: v.y), time: t))
            if model.interpreter.isAnimating { startLink() }
        default:
            break
        }
    }

    override func removeFromSuperview() {
        link?.invalidate()
        link = nil
        super.removeFromSuperview()
    }

    // MARK: soft keyboard (UIKeyInput)

    @objc private func keyboardsChanged() { syncFirstResponder() }

    #if DEBUG
    /// Debug `-FarhandIgnoreHardwareKeyboard YES`: a headless Simulator reports a GameController
    /// keyboard that UIKit doesn't count as hardware, so the soft keyboard would come up on its
    /// own (scripts/store-shots.sh).
    private static let ignoresHardwareKeyboard = UserDefaults.standard.bool(forKey: "FarhandIgnoreHardwareKeyboard")
    #else
    private static let ignoresHardwareKeyboard = false
    #endif

    /// First responder while the soft keyboard is requested or a hardware keyboard is attached.
    func syncFirstResponder() {
        guard window != nil else { return }
        let want = softKeyboardRequested || (!Self.ignoresHardwareKeyboard && GCKeyboard.coalesced != nil)
        if want, !isFirstResponder { becomeFirstResponder() }
        if !want, isFirstResponder { resignFirstResponder() }
    }

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true } // so backspace always fires
    var autocorrectionType: UITextAutocorrectionType { get { .no } set {} }
    var autocapitalizationType: UITextAutocapitalizationType { get { .none } set {} }
    var smartQuotesType: UITextSmartQuotesType { get { .no } set {} }
    var smartDashesType: UITextSmartDashesType { get { .no } set {} }
    var spellCheckingType: UITextSpellCheckingType { get { .no } set {} }
    var keyboardAppearance: UIKeyboardAppearance { get { .dark } set {} }

    func insertText(_ text: String) { model.type(text) }
    func deleteBackward() { model.tapKey(usage: 0x2A) }

    // MARK: hardware keyboard

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for p in presses { if let k = p.key { send(k, down: true); handled = true } }
        if !handled { super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for p in presses { if let k = p.key { send(k, down: false); handled = true } }
        if !handled { super.pressesEnded(presses, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        model.send([Channel.releaseAll])
        super.pressesCancelled(presses, with: event)
    }

    private func send(_ k: UIKey, down: Bool) {
        let usage = UInt32(k.keyCode.rawValue)
        guard usage > 3 else { return }
        model.send([Channel.key(usage: usage, down: down, modifiers: KeyMapping.modifiers(iosFlags: k.modifierFlags.rawValue))])
    }
}
