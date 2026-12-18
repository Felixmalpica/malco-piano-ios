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
let songsSection = "Canciones"

/// La música que acompaña a un MIDI lleva su mismo nombre, al lado.
func musicFile(_ midi: URL) -> URL { midi.deletingPathExtension().appendingPathExtension("m4a") }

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
    /// De 0 a 1. Solo la música; las teclas tienen su propio volumen.
    @Published var musicVolume = UserDefaults.standard.object(forKey: "musicVolume") as? Double ?? 0.6 {
        didSet { UserDefaults.standard.set(musicVolume, forKey: "musicVolume"); applyMusic() }
    }
    // Los discos PianoDisc medidos llevan las notas 0,25 s antes que la música.
    @Published var lead = UserDefaults.standard.object(forKey: "lead") as? Double ?? 0.25 {
        didSet { UserDefaults.standard.set(lead, forKey: "lead"); applyMusic() }
    }
    @Published var pc = UserDefaults.standard.string(forKey: "pc") ?? "" {
        didSet { UserDefaults.standard.set(pc, forKey: "pc") }
    }
    @Published private(set) var syncing: String?
    @Published var follow = UserDefaults.standard.bool(forKey: "follow") {
        didSet { UserDefaults.standard.set(follow, forKey: "follow"); apply() }
    }
    @Published var playAllKeys = UserDefaults.standard.bool(forKey: "playAllKeys") {
        didSet { UserDefaults.standard.set(playAllKeys, forKey: "playAllKeys"); apply() }
    }
    private(set) var engine: Engine!

    // Carpetas que el usuario copia al iPad: Documents/<sección>/<álbum>/*.mid.
    // Cada sección abre con un modo ya probado en el piano, no con un volumen nuevo.
    static let sections: [(name: String, mode: Mode)] = [(songsSection, .cena), ("Soft", .ambiente), ("Dinner", .cena), ("Super Soft", .nocturno)]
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
        applyMusic()
    }

    private func applyMusic() { engine.set(musicVolume: musicVolume, lead: lead) }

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
        try? FileManager.default.removeItem(at: musicFile(piece.url))  // no todas tienen música
        do { try FileManager.default.removeItem(at: piece.url) } catch { notice = error.localizedDescription }
        reload()
    }

    // MARK: Traer de la PC

    private struct Remote: Decodable {
        let id, titulo: String
        let app: Int?
    }

    private struct Local: Codable {
        var version: Int
        var name: String
    }

    /// Baja lo nuevo. Lo que se borró en el iPad no vuelve hasta que cambie en la PC.
    func sync() async {
        guard syncing == nil else { return }
        let text = pc.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let root = URL(string: text.contains("://") ? text : "https://" + text), root.host != nil else {
            notice = "Escribe la dirección de la PC"
            return
        }
        syncing = "Buscando canciones…"
        defer { syncing = nil; reload() }
        do {
            let folder = documents.appendingPathComponent(songsSection)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let record = URL.applicationSupportDirectory.appendingPathComponent("pc.json")
            try FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
            var have = (try? JSONDecoder().decode([String: Local].self, from: Data(contentsOf: record))) ?? [:]
            let songs = try JSONDecoder().decode([Remote].self, from: await fetch(root.appendingPathComponent("api/canciones")))
            let new = songs.filter { $0.app != nil && have[$0.id]?.version != $0.app }
            for (i, song) in new.enumerated() {
                syncing = "\(i + 1) de \(new.count): \(song.titulo)"
                let from = root.appendingPathComponent("api/canciones/\(song.id)")
                let midi = try await fetch(from.appendingPathComponent("piano.mid"))
                guard try !Song(midi).notes.isEmpty else { throw MidiError.unsupported }
                let music = try await fetch(from.appendingPathComponent("musica.m4a"))
                let taken = Set(have.filter { $0.key != song.id }.map(\.value.name))
                let clean = song.titulo.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: " ")
                var name = clean, n = 2
                while taken.contains(name) { name = "\(clean) \(n)"; n += 1 }
                let target = folder.appendingPathComponent(name + ".mid")
                try music.write(to: musicFile(target), options: .atomic)  // la música primero: la pieza aparece completa
                try midi.write(to: target, options: .atomic)
                have[song.id] = Local(version: song.app ?? 0, name: name)
                try JSONEncoder().encode(have).write(to: record, options: .atomic)
            }
            notice = new.isEmpty ? "Ya tienes todas las canciones" : "Canciones nuevas: \(new.count)"
            reload()
            section = songsSection
        } catch is URLError {
            notice = "No encuentro la PC. Revisa que Tailscale esté conectado y que MALCO PianoDisc esté abierta en la PC"
        } catch {
            notice = "No se pudieron traer las canciones: \(error.localizedDescription)"
        }
    }

    private func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    // MARK: Salir de la app

    func leaveScreen() {
        // Unos segundos más para que el Bluetooth termine de soltar las teclas.
        let task = UIApplication.shared.beginBackgroundTask()
        engine.leaveScreen()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { UIApplication.shared.endBackgroundTask(task) }
    }
}
