import Foundation

enum SproutLocal {
    static let prefix = "beary.sprout.v1."
    static func key(_ owner: Int) -> String { prefix + String(owner) }

    static func clear(owner: Int? = nil) -> Bool {
        let defaults = UserDefaults.standard
        let keys = owner.map { [key($0)] } ?? defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) }
        keys.forEach { defaults.removeObject(forKey: $0) }
        return keys.allSatisfy { defaults.object(forKey: $0) == nil }
    }
}

