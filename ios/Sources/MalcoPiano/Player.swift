import PianoCore
import SwiftUI
import UIKit

struct Piece: Identifiable, Equatable {
    let url: URL
    let imported: Bool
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
        let included = midis(Bundle.module.resourceURL?.appendingPathComponent("Musica"))
            .map { Piece(url: $0, imported: false) }
        let imported = midis(documents).map { Piece(url: $0, imported: true) }
        pieces = (included + imported).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        engine.set(playlist: pieces.map(\.url))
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
