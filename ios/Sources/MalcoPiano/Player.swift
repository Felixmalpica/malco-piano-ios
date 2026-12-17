import PianoCore
import SwiftUI
import UIKit

// SwiftPM (xtool) mete los recursos en Bundle.module; el proyecto Xcode de TestFlight, en Bundle.main.
#if SWIFT_PACKAGE
let musicBundle = Bundle.module
#else
let musicBundle = Bundle.main
#endif

let mineSection = "Mis piezas"

struct Piece: Identifiable, Equatable {
    let url: URL
    let imported: Bool
    var section = mineSection
    var album = ""
    var id: URL { url }
    var title: String { url.deletingPathExtension().lastPathComponent }
}

@MainActor
final class Player: ObservableObject {
    @Published private(set) var status = Status()
    @Published private(set) var pieces: [Piece] = []
    @Published var notice = ""
    // El volumen no se recuerda a propósito: la app siempre arranca suave.
    @Published private(set) var volume = Mode.nocturno.volume
    @Published private(set) var mode = Mode.nocturno
    @Published var follow = UserDefaults.standard.bool(forKey: "follow") {
        didSet { UserDefaults.standard.set(follow, forKey: "follow"); apply() }
    }
    @Published var playAllKeys = UserDefaults.standard.bool(forKey: "playAllKeys") {
        didSet { UserDefaults.standard.set(playAllKeys, forKey: "playAllKeys"); apply() }
    }
    private(set) var engine: Engine!

    // Carpetas que el usuario copia al iPad: Documents/<sección>/<álbum>/*.mid.
    // Cada sección abre con un modo ya probado en el piano, no con un volumen nuevo.
    static let sections: [(name: String, mode: Mode)] = [("Soft", .ambiente), ("Dinner", .cena), ("Super Soft", .nocturno)]
    static let mine = mineSection
    @Published var section = UserDefaults.standard.string(forKey: "section") ?? Player.mine {
        didSet { UserDefaults.standard.set(section, forKey: "section"); sendPlaylist() }
    }
    var sectionNames: [String] {
        Self.sections.map(\.name).filter { name in pieces.contains { $0.section == name } } + [Self.mine]
    }

    init() {
        engine = Engine { [weak self] status in
            Task { @MainActor in self?.receive(status) }
        }
        reload()
        apply()
    }

    private func receive(_ status: Status) {
        self.status = status
        // Si el iPad se bloquea, la app se congela y la música se corta.
        UIApplication.shared.isIdleTimerDisabled = status.play == .playing || status.queued
    }

    private func apply() {
        engine.set(volume: volume, mode: mode, follow: follow, skipClashing: !playAllKeys)
    }

    func setVolume(_ value: Double) {
        volume = (value * 2).rounded() / 2
        apply()
    }

    func setMode(_ value: Mode) {
        mode = value
        volume = value.volume
        apply()
    }

    // MARK: Lista

    private var documents: URL { URL.documentsDirectory }

    func reload() {
        func midis(_ folder: URL?) -> [URL] {
            guard let folder else { return [] }
            let all = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            return (all ?? []).filter { ["mid", "midi"].contains($0.pathExtension.lowercased()) }
        }
        let included = midis(musicBundle.resourceURL?.appendingPathComponent("Musica"))
            .map { Piece(url: $0, imported: false) }
        var found = included + midis(documents).map { Piece(url: $0, imported: true) }
        for s in Self.sections {
            let root = documents.appendingPathComponent(s.name)
            guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in walk where ["mid", "midi"].contains(url.pathExtension.lowercased()) {
                let parent = url.deletingLastPathComponent().lastPathComponent
                found.append(Piece(url: url, imported: true, section: s.name, album: parent == s.name ? "" : parent))
            }
        }
        pieces = found.sorted {
            $0.album == $1.album ? $0.title.localizedStandardCompare($1.title) == .orderedAscending
                : $0.album.localizedStandardCompare($1.album) == .orderedAscending
        }
        if !sectionNames.contains(section) { section = Self.mine }
        sendPlaylist()
    }

    private func sendPlaylist() {
        engine.set(playlist: pieces.filter { $0.section == section }.map(\.url))
    }

    func album(of url: URL) -> String { pieces.first { $0.url == url }?.album ?? "" }

    func open(_ piece: Piece) {
        if let mode = Self.sections.first(where: { $0.name == piece.section })?.mode, mode != self.mode {
            setMode(mode)
        }
        engine.open(piece.url)
    }

    func add(_ urls: [URL]) {
        var failed: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                guard try !Song(data).notes.isEmpty else { throw MidiError.unsupported }
                try data.write(to: documents.appendingPathComponent(url.lastPathComponent), options: .atomic)
            } catch {
                failed.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        notice = failed.joined(separator: "\n")
        reload()
    }

    func delete(_ piece: Piece) {
        guard piece.imported else { return }
        if status.song == piece.url { engine.stop() }
        do { try FileManager.default.removeItem(at: piece.url) } catch { notice = error.localizedDescription }
        reload()
    }

    // MARK: Salir de la app

    func leaveScreen() {
        // Unos segundos más para que el Bluetooth termine de soltar las teclas.
        let task = UIApplication.shared.beginBackgroundTask()
        engine.leaveScreen()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { UIApplication.shared.endBackgroundTask(task) }
    }
}
