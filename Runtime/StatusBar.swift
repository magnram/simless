// SPDX-License-Identifier: Apache-2.0
// Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE.

import UIKit

/// Draws a stand-in for the iPhone's status bar in a picture, always at 9:41 so that pictures repeat.
/// Like the real one it has no background, and follows the screen's wish for light content or none.
enum StatusBar {
    @MainActor static func draw(in bounds: CGRect, root: UIViewController) {
        // Only the phones with a Dynamic Island: an iPhone SE's and an iPad's bar look different.
        guard bounds.width < 600, bounds.height > 800 else { return }
        var top = root
        while let p = top.presentedViewController, !p.isBeingDismissed,
              p.modalPresentationStyle == .fullScreen || p.modalPresentationCapturesStatusBarAppearance { top = p }
        var hides = top, styles = top
        while let c = hides.childForStatusBarHidden { hides = c }
        while let c = styles.childForStatusBarStyle { styles = c }
        guard !hides.prefersStatusBarHidden else { return }
        let light: Bool = switch styles.preferredStatusBarStyle {
        case .lightContent: true
        case .darkContent: false
        default: styles.traitCollection.userInterfaceStyle == .dark
        }
        let color: UIColor = light ? .white : .black, right = bounds.maxX, middle = bounds.minY + 32.7
        color.setFill()

        let time = "9:41" as NSString
        let font = UIFont.systemFont(ofSize: 17, weight: .semibold)
        let size = time.size(withAttributes: [.font: font])
        time.draw(at: CGPoint(x: bounds.minX + 73.8 - size.width / 2, y: middle - size.height / 2),
                  withAttributes: [.font: font, .foregroundColor: color])

        // Signal: four bars.
        for (i, h) in [4.0, 6.3, 9.2, 12.2].enumerated() {
            UIBezierPath(roundedRect: CGRect(x: right - 114.3 + CGFloat(i) * 5.3, y: middle + 6.1 - h, width: 3.2, height: h), cornerRadius: 1).fill()
        }
        // Wi-Fi: three bands of a fan, from its point up.
        let tip = CGPoint(x: right - 79.3, y: middle + 6.2)
        for (inner, outer) in [(0.0, 4.2), (6.0, 8.4), (10.2, 12.5)] {
            let band = UIBezierPath()
            band.addArc(withCenter: tip, radius: outer, startAngle: -.pi * 0.745, endAngle: -.pi * 0.255, clockwise: true)
            if inner == 0 { band.addLine(to: tip) } else {
                band.addArc(withCenter: tip, radius: inner, startAngle: -.pi * 0.255, endAngle: -.pi * 0.745, clockwise: false)
            }
            band.close()
            band.fill()
        }
        // Battery, full, and its nub.
        UIBezierPath(roundedRect: CGRect(x: right - 62.8, y: middle - 6.5, width: 25, height: 13), cornerRadius: 4.2).fill()
        UIBezierPath(roundedRect: CGRect(x: right - 36.8, y: middle - 2.1, width: 1.5, height: 4.2), cornerRadius: 0.75).fill()
    }
}
