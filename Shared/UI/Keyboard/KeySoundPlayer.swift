import VimeCore
import AudioToolbox
import Foundation

/// Plays the key click as a system sound; every key plays the same click.
///
/// System sounds follow the ring/silent switch, never take the audio session
/// and so never pause or duck music. A bundled pack is registered once
/// (`prepare`) so a press only hands an ID to the sound server.
@MainActor
final class KeySoundPlayer {
    /// The system keyboard's click.
    nonisolated static let systemClick: SystemSoundID = 1104

    static let shared = KeySoundPlayer()

    private let bundle: Bundle
    private let playSound: (SystemSoundID) -> Void
    private let random: () -> Double
    /// Each pack's barely different variants of its one sound.
    private var packs: [KeySoundScheme: [SystemSoundID]] = [:]

    init(bundle: Bundle = .main,
         playSound: @escaping (SystemSoundID) -> Void = { AudioServicesPlaySystemSound($0) },
         random: @escaping () -> Double = { Double.random(in: 0..<1) }) {
        self.bundle = bundle
        self.playSound = playSound
        self.random = random
    }

    /// Registers a pack's sounds ahead of the first press. Cheap when already loaded.
    func prepare(_ scheme: KeySoundScheme) {
        guard scheme != .system, packs[scheme] == nil else { return }
        packs[scheme] = (1...3).compactMap { index in
            guard let url = bundle.url(forResource: "KeySound-\(scheme.rawValue)-\(index)", withExtension: "wav") else { return nil }
            var id: SystemSoundID = 0
            return AudioServicesCreateSystemSoundID(url as CFURL, &id) == noErr ? id : nil
        }
    }

    /// The sound the next press plays under `scheme`, or nil when the pack is missing.
    func sound(for scheme: KeySoundScheme) -> SystemSoundID? {
        guard scheme != .system else { return Self.systemClick }
        prepare(scheme)
        guard let variants = packs[scheme], !variants.isEmpty else { return nil }
        return variants[min(variants.count - 1, Int(random() * Double(variants.count)))]
    }

    func play(_ scheme: KeySoundScheme) {
        if let id = sound(for: scheme) { playSound(id) }
    }

    /// Unregisters every loaded pack; the next press loads its pack again.
    func release() {
        for id in packs.values.joined() { AudioServicesDisposeSystemSoundID(id) }
        packs = [:]
    }
}
