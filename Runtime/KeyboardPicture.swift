// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import UIKit

/// Draws a stand-in for the iPhone's keyboard in a picture: a hidden host has only the place it takes
/// (UIAutomation's `Keyboard`). A field behind it stays hidden, as on an iPhone.
enum KeyboardPicture {
    @MainActor static func draw(in frame: CGRect, for input: UITextInputTraits?, dark: Bool) {
        let back = dark ? UIColor(white: 0.17, alpha: 1) : UIColor(red: 0.875, green: 0.882, blue: 0.902, alpha: 1)
        let key = dark ? UIColor(white: 0.42, alpha: 1) : .white, ink: UIColor = dark ? .white : .black
        back.setFill()
        UIRectFill(frame)

        func cap(_ r: CGRect, _ text: String? = nil, size: CGFloat = 23, symbol: String? = nil, fill: UIColor? = nil, ink own: UIColor? = nil) {
            (fill ?? key).setFill()
            UIBezierPath(roundedRect: r, cornerRadius: min(8.5, r.height / 2)).fill()
            if let text {
                let s = NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: size), .foregroundColor: own ?? ink])
                let t = s.size()
                s.draw(at: CGPoint(x: r.midX - t.width / 2, y: r.midY - t.height / 2))
            }
            if let symbol, let i = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18))?
                .withTintColor(own ?? ink, renderingMode: .alwaysOriginal) {
                i.draw(at: CGPoint(x: r.midX - i.size.width / 2, y: r.midY - i.size.height / 2))
            }
        }

        let edge: CGFloat = 6.5, gap: CGFloat = 6, wide = frame.width - 2 * edge
        // The home indicator's area under the keys has the globe and the microphone.
        let bottom = min(74, frame.height * 0.22)
        if let type = input?.keyboardType, [.numberPad, .decimalPad, .asciiCapableNumberPad, .phonePad].contains(type) {
            let rows = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], [type == .decimalPad ? "," : "", "0", "⌫"]]
            let w = (wide - 2 * gap) / 3, h = (frame.height - bottom - 8 - 3 * 7) / 4
            for (r, row) in rows.enumerated() {
                for (c, label) in row.enumerated() where !label.isEmpty {
                    let place = CGRect(x: frame.minX + edge + CGFloat(c) * (w + gap), y: frame.minY + 8 + CGFloat(r) * (h + 7), width: w, height: h)
                    if label == "⌫" { cap(place, symbol: "delete.left", fill: .clear) } else { cap(place, label, size: 25) }
                }
            }
            return
        }
        let suggestions: CGFloat = frame.height > 250 ? 44 : 0, w = (wide - 9 * gap) / 10
        let h = (frame.height - bottom - suggestions - 3 * 11) / 4
        func y(_ row: Int) -> CGFloat { frame.minY + suggestions + CGFloat(row) * (h + 11) }
        let capitals = input?.autocapitalizationType ?? .sentences == .sentences
        for (r, letters) in ["QWERTYUIOP", "ASDFGHJKL", "ZXCVBNM"].enumerated() {
            let across = CGFloat(letters.count) * (w + gap) - gap
            for (c, letter) in letters.enumerated() {
                cap(CGRect(x: frame.midX - across / 2 + CGFloat(c) * (w + gap), y: y(r), width: w, height: h), capitals ? "\(letter)" : letter.lowercased())
            }
        }
        let side = w * 1.3
        cap(CGRect(x: frame.minX + edge, y: y(2), width: side, height: h), symbol: capitals ? "shift.fill" : "shift")
        cap(CGRect(x: frame.maxX - edge - side, y: y(2), width: side, height: h), symbol: "delete.left")
        let ends = w * 2.5 + gap
        cap(CGRect(x: frame.minX + edge, y: y(3), width: ends, height: h), "123", size: 17)
        cap(CGRect(x: frame.minX + edge + ends + gap, y: y(3), width: wide - 2 * (ends + gap), height: h))
        cap(CGRect(x: frame.maxX - edge - ends, y: y(3), width: ends, height: h), symbol: "return.left")
    }
}
