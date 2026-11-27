import FarhandClient
import FarhandCore
import UIKit

/// Full-screen view: Metal video underneath, raw multi-touch on top fed to the
/// gesture interpreter, plus hardware/soft keyboard input.
final class TouchSurfaceView: UIView, UIKeyInput {
    let model: RemoteSessionModel
    private var link: CADisplayLink?

    init(model: RemoteSessionModel) {
        self.model = model
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        backgroundColor = UIColor(red: 11 / 255, green: 13 / 255, blue: 16 / 255, alpha: 1)
        addSubview(model.videoView)
        model.videoView.isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        model.videoView.frame = bounds
        model.layout(viewSize: bounds.size, backingScale: window?.screen.scale ?? 3)
    }

    // MARK: touches

    private func activePoints(_ event: UIEvent?) -> [CGPoint] {
        (event?.allTouches ?? []).filter { $0.phase != .ended && $0.phase != .cancelled && $0.view === self }.map { $0.location(in: self) }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { feed(event) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { feed(event) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { feed(event) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { feed(event) }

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

    override func removeFromSuperview() {
        link?.invalidate()
        link = nil
        super.removeFromSuperview()
    }

    // MARK: soft keyboard (UIKeyInput)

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
