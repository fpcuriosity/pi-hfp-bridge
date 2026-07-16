import AppKit

/// A small floating panel: incoming call (caller ID + Answer/Decline) and the
/// in-call state (Hang Up). Button taps invoke the closures.
final class CallPanel: NSObject {
    var onAnswer: (() -> Void)?
    var onDecline: (() -> Void)?
    var onHangup: (() -> Void)?

    private var panel: NSPanel?

    // MARK: - public API

    func showIncoming(number: String?, name: String?) {
        show(title: "📞 Incoming call",
             caller: display(number: number, name: name),
             buttons: [("Decline", .red, #selector(declineTapped)),
                       ("Answer", .green, #selector(answerTapped))])
    }

    func showActive(number: String?, name: String?, calling: Bool) {
        show(title: calling ? "Calling…" : "On call",
             caller: display(number: number, name: name),
             buttons: [("Hang Up", .red, #selector(hangupTapped))])
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }

    // MARK: - building

    private func display(number: String?, name: String?) -> String {
        let n = (name ?? "").trimmingCharacters(in: .whitespaces)
        let num = (number ?? "").trimmingCharacters(in: .whitespaces)
        if !n.isEmpty { return num.isEmpty ? n : "\(n)\n\(num)" }
        return num.isEmpty ? "Unknown" : num
    }

    private func show(title: String, caller: String,
                      buttons: [(String, NSColor, Selector)]) {
        let p = panel ?? makePanel()
        panel = p

        let titleLabel = label(title, size: 13, weight: .semibold, color: .secondaryLabelColor)
        let callerLabel = label(caller, size: 22, weight: .medium, color: .labelColor)
        callerLabel.alignment = .center
        callerLabel.maximumNumberOfLines = 2

        let buttonRow = NSStackView()
        buttonRow.orientation = .horizontal
        buttonRow.distribution = .fillEqually
        buttonRow.spacing = 12
        for (label, color, action) in buttons {
            buttonRow.addArrangedSubview(button(label, color: color, action: action))
        }

        let stack = NSStackView(views: [titleLabel, callerLabel, buttonRow])
        stack.orientation = .vertical
        stack.spacing = 14
        stack.alignment = .centerX
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            buttonRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
        ])
        p.contentView = content
        p.setContentSize(NSSize(width: 320, height: 170))
        p.center()
        p.orderFrontRegardless()
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 170),
                        styleMask: [.titled, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.title = "mac-hfp"
        p.level = .floating
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true
        return p
    }

    private func label(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = color
        return l
    }

    private func button(_ title: String, color: NSColor, action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        b.controlSize = .large
        b.bezelColor = color
        b.contentTintColor = .white
        return b
    }

    // MARK: - actions

    @objc private func answerTapped() { onAnswer?() }
    @objc private func declineTapped() { onDecline?() }
    @objc private func hangupTapped() { onHangup?() }
}
