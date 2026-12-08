import AppKit
import BrowserCore

// 038: setting a control's tooltip with its key (spec FR-003). The wording is BrowserCore's (`TooltipText`, `tip.*`).

extension NSButton {
    /// The button's key as a tooltip names it: "↩", "Esc", "⌘N", a bare letter; nil without one.
    var tooltipKey: String? {
        // Return and Esc press the button whatever the mask says (NSWindow's default and cancel buttons).
        if keyEquivalent == "\r" || keyEquivalent == "\u{1b}" { return TooltipText.keyName(keyEquivalent) }
        let flags = keyEquivalentModifierMask
        return TooltipText.keyName(keyEquivalent, command: flags.contains(.command), shift: flags.contains(.shift),
                                   option: flags.contains(.option), control: flags.contains(.control))
    }

    /// `text`, then this button's key. Call it after the key equivalent is set.
    func setTip(_ text: String) {
        toolTip = TooltipText.with(text, key: tooltipKey)
    }

    /// Cancel, OK, Close: the title and its key ("Cancel Esc").
    func setStandardTip() {
        setTip(title)
    }
}

extension NSAlert {
    /// Each button's tooltip, in button order, with its key; nil (or a missing entry) keeps the standard one (the
    /// title and its key: Cancel, OK, Close). Call it once the buttons and their keys are set.
    func setTips(_ tips: String?...) {
        for (index, button) in buttons.enumerated() {
            let tip = index < tips.count ? tips[index] : nil
            if let tip { button.setTip(tip) } else { button.setStandardTip() }
        }
    }
}
