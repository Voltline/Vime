import VimeCore
import Foundation

extension KeyboardEmojiAvailability {
    private static let queue = DispatchQueue(label: "com.Voltline.Vime.emoji", qos: .userInitiated)
    // Only accessed on queue; catalogs are immutable during a keyboard session.
    private static var cache: [String: [KeyboardSymbolCatalog.Item]] = [:]

    static func load(_ group: KeyboardSymbolCatalog.Group,
                     completion: @escaping ([KeyboardSymbolCatalog.Item]) -> Void) {
        queue.async {
            let items = cache[group.name] ?? group.items.filter { supports($0.text) }
            cache[group.name] = items
            DispatchQueue.main.async { completion(items) }
        }
    }
}
