import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Share text (or a web link) to Examined Human: it waits, unsent, in the coach's message box the next time
/// the app opens, as on Android. Nothing is sent anywhere from here.
final class ShareViewController: UIViewController {
    private static let limit = 2000

    override func viewDidLoad() {
        super.viewDidLoad()
        let model = ShareModel()
        model.onCancel = { [weak self] in
            self?.extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
        }
        model.onSave = { [weak self] text in
            CoachStore.setLaunchRoute("share:" + text)
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([host.view.topAnchor.constraint(equalTo: view.topAnchor), host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                                     host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor), host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)])
        host.didMove(toParent: self)
        load { text in DispatchQueue.main.async { model.text = Self.clip(text) } }
    }

    /// At most 2000 UTF-16 units, never splitting a character.
    static func clip(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var out = ""
        var units = 0
        for character in trimmed {
            units += character.utf16.count
            if units > limit { break }
            out.append(character)
        }
        return out
    }

    private func load(_ done: @escaping (String) -> Void) {
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let parts = Parts()
        let group = DispatchGroup()
        for item in items {
            if let text = item.attributedContentText?.string, !text.isEmpty { parts.add(text) }
            for provider in item.attachments ?? [] {
                let type = provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) ? UTType.plainText
                    : provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) ? UTType.url : nil
                guard let type else { continue }
                group.enter()
                provider.loadItem(forTypeIdentifier: type.identifier) { value, _ in
                    let text = (value as? String) ?? (value as? URL)?.absoluteString ?? (value as? Data).flatMap { String(data: $0, encoding: .utf8) }
                    if let text, !text.isEmpty { parts.add(text) }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            var seen = Set<String>()
            done(parts.all.filter { seen.insert($0).inserted }.joined(separator: "\n"))
        }
    }
}

/// What the item providers hand back, each on its own thread.
private final class Parts: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []

    func add(_ text: String) { lock.withLock { list.append(text) } }

    var all: [String] { lock.withLock { list } }
}

final class ShareModel: ObservableObject {
    @Published var text = ""
    var onCancel: () -> Void = {}
    var onSave: (String) -> Void = { _ in }
}

private struct ShareView: View {
    @ObservedObject var model: ShareModel
    private let paper = Color(red: 0x11 / 255, green: 0x11 / 255, blue: 0x11 / 255)
    private let amber = Color(red: 1, green: 0xB3 / 255, blue: 0x47 / 255)

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                TextEditor(text: $model.text)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel("Message for the coach")
                Text("It waits, unsent, in the coach’s message box when you next open Examined Human.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding()
            .background(paper)
            .navigationTitle("Log with coach")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: model.onCancel) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { model.onSave(ShareViewController.clip(model.text)) }
                        .disabled(model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .tint(amber)
        .preferredColorScheme(.dark)
    }
}
