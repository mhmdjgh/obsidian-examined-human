import UIKit

/// Covers the page: while the app is locked, in the app switcher's snapshot (App lock or Hide from screen
/// recording on), and while the screen is recorded or mirrored (Hide from screen recording on).
final class PrivacyCover: UIView {
    enum Mode: Equatable {
        case locked, noPasscode, recording, switcher
        case failed(String)
    }

    var onUnlock: (() -> Void)?
    private let message = UILabel()
    private let button = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(red: 17 / 255, green: 17 / 255, blue: 17 / 255, alpha: 1)
        overrideUserInterfaceStyle = .dark
        isHidden = true

        let icon = UIImageView(image: Self.portico(size: 88))
        icon.layer.cornerRadius = 20
        icon.layer.cornerCurve = .continuous
        icon.clipsToBounds = true
        icon.isAccessibilityElement = false

        message.textColor = UIColor(white: 0.8, alpha: 1)
        message.font = .preferredFont(forTextStyle: .body)
        message.adjustsFontForContentSizeCategory = true
        message.numberOfLines = 0
        message.textAlignment = .center

        var style = UIButton.Configuration.filled()
        style.baseBackgroundColor = UIColor(red: 0xE7 / 255, green: 0xBF / 255, blue: 0x80 / 255, alpha: 1)
        style.baseForegroundColor = UIColor(red: 0x14 / 255, green: 0x2E / 255, blue: 0x2A / 255, alpha: 1)
        style.cornerStyle = .large
        style.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 22, bottom: 14, trailing: 22)
        button.configuration = style
        button.accessibilityIdentifier = "unlock"
        button.addAction(UIAction { [weak self] _ in self?.onUnlock?() }, for: .primaryActionTriggered)

        let stack = UIStackView(arrangedSubviews: [icon, message, button])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 22
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 88), icon.heightAnchor.constraint(equalToConstant: 88),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: layoutMarginsGuide.trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("Not used from a storyboard") }

    func show(_ mode: Mode) {
        isHidden = false
        accessibilityViewIsModal = true
        switch mode {
        case .locked:
            message.text = nil
            setButton("Unlock Examined Human")
        case .noPasscode:
            message.text = nil
            setButton("Set a passcode in the Settings app, then tap here")
        case .recording:
            message.text = "Hidden while the screen is recorded or mirrored."
            setButton(nil)
        case .switcher:
            message.text = nil
            setButton(nil)
        case .failed(let text):
            message.text = text
            setButton(nil)
        }
        message.isHidden = message.text == nil
    }

    func hide() {
        isHidden = true
        accessibilityViewIsModal = false
    }

    private func setButton(_ title: String?) {
        button.isHidden = title == nil
        button.configuration?.title = title
    }

    /// The app icon's portico, drawn like android/res/drawable/portico.xml.
    static func portico(size: CGFloat) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { context in
            let cg = context.cgContext
            cg.scaleBy(x: size / 96, y: size / 96)
            cg.setFillColor(UIColor(red: 0x14 / 255, green: 0x2E / 255, blue: 0x2A / 255, alpha: 1).cgColor)
            cg.fill(CGRect(x: 0, y: 0, width: 96, height: 96))
            let roof = CGMutablePath()
            roof.addLines(between: [CGPoint(x: 16, y: 35), CGPoint(x: 48, y: 16), CGPoint(x: 80, y: 35), CGPoint(x: 80, y: 40), CGPoint(x: 16, y: 40)])
            roof.closeSubpath()
            roof.addLines(between: [CGPoint(x: 26, y: 34), CGPoint(x: 70, y: 34), CGPoint(x: 48, y: 22)])
            roof.closeSubpath()
            cg.addPath(roof)
            cg.setFillColor(UIColor(red: 0xE7 / 255, green: 0xBF / 255, blue: 0x80 / 255, alpha: 1).cgColor)
            cg.fillPath(using: .evenOdd)
            cg.setFillColor(UIColor(red: 1, green: 0xF8 / 255, blue: 0xE9 / 255, alpha: 1).cgColor)
            for column in [CGRect(x: 25, y: 45, width: 7, height: 22), CGRect(x: 44, y: 45, width: 8, height: 22),
                           CGRect(x: 64, y: 45, width: 7, height: 22), CGRect(x: 18, y: 72, width: 60, height: 6)] {
                cg.fill(column)
            }
        }
    }
}
