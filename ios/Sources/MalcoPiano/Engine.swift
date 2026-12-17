import Foundation
import PianoCore

struct Status: Equatable {
    enum Play { case stopped, playing, paused }
    var play = Play.stopped
    var position = 0.0
    var duration = 0.0
    var song: URL?
    var queued = false
    var message = ""
    var device: String?
    var devices: [MidiDevice] = []
}

/// Todo ocurre en una sola cola: la parada nunca se cruza con una nota a medio enviar.
final class Engine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "piano", qos: .userInteractive)
    private let out = MidiOut()
    private let publish: (Status) -> Void
    private var status = Status()
    private var target: MidiDevice?
    private var wanted = UserDefaults.standard.object(forKey: "piano") as? Int
    private var playlist: [URL] = []
    private var events: [Event] = []
    private var index = 0
    private var base = 0.0
    private var lastPublish = 0.0
    private var pedals: [Int: Int] = [:]
    private var timer: DispatchSourceTimer?

    private var volume = Mode.nocturno.volume
    private var mode = Mode.nocturno
    private var follow = false
    private var skipClashing = true

    init(publish: @escaping (Status) -> Void) {
        self.publish = publish
        out.onChange = { [weak self] in self?.refreshDevices() }
        refreshDevices()
    }

    // MARK: Órdenes

    func set(volume: Double, mode: Mode, follow: Bool, skipClashing: Bool) {
        queue.async { [self] in
            (self.volume, self.mode, self.follow, self.skipClashing) = (volume, mode, follow, skipClashing)
            if !follow, status.queued { halt(); changed() }
        }
    }

    func set(playlist: [URL]) { queue.async { self.playlist = playlist } }

    func choose(_ device: MidiDevice) {
        queue.async { [self] in
            if let target, target.id != device.id {
                stopMusic()
                self.target = nil
            }
            wanted = Int(device.id)
            UserDefaults.standard.set(wanted, forKey: "piano")
            updateLink()
        }
    }

    func open(_ url: URL) {
        queue.async { [self] in
            stopMusic()
            if load(url) { start() }
            changed()
        }
    }

    func toggle() {
        queue.async { [self] in
            if status.play == .playing { pause(message: "") } else { start() }
            changed()
        }
    }

    func skip(_ by: Int) { queue.async { [self] in advance(by); changed() } }

    func stop() { queue.async { [self] in status.message = ""; stopMusic(); changed() } }

    func emergency() {
        queue.async { [self] in
            stopMusic()
            status.message = target != nil && release()
                ? "Parada de emergencia: teclas y pedales liberados"
                : "PARADA SIN CONEXIÓN: no se pudo liberar el piano. Apaga el Prodigy II"
            changed()
        }
    }

    /// Espera a que se suelte todo: iPadOS congela la app poco después de salir de ella.
    func leaveScreen() {
        queue.sync {
            guard status.play == .playing || status.queued else { return }
            pause(message: "La música se pausó al salir de la app")
            changed()
        }
    }

    func refreshDevices() { queue.async { self.updateLink() } }

    // MARK: Conexión

    private func updateLink() {
        status.devices = out.devices()
        let found = status.devices.first { Int($0.id) == wanted }
            ?? status.devices.first { $0.name.lowercased().contains("prodigy") }
        if let found {
            let isNew = target?.endpoint != found.endpoint
            if isNew, status.play == .playing { pause(message: "La conexión cambió. Pulsa Tocar para seguir") }
            target = found
            // Por si otra app o un corte dejaron algo pisado. La música nunca se reanuda sola.
            if isNew {
                if status.message.hasPrefix("Se perdió") { status.message = "Conexión recuperada" }
                _ = release()
            }
        } else if target != nil {
            halt()
            if status.play == .playing { status.play = .paused }
            target = nil
            status.message = "Se perdió la conexión. Si una tecla o un pedal sigue pisado, apaga el Prodigy II"
        }
        status.device = target?.name
        changed()
    }

    private func send(_ messages: [[UInt8]]) -> Bool {
        guard let target else { return false }
        return out.send(messages, to: target.endpoint)
    }

    /// Suelta las 88 teclas y los tres pedales con mensajes explícitos.
    private func release() -> Bool {
        send(Song.pedalControls.map { [0xB0, UInt8($0), 0] } + Song.keys.map { [0x80, UInt8($0), 0] })
    }

    // MARK: Reproducción

    private func load(_ url: URL) -> Bool {
        do {
            let song = try Song(Data(contentsOf: url))
            events = perform(song, skipping: skipClashing ? clashingKeys : [])
            status.song = url
            status.duration = song.duration
            rewind()
            return true
        } catch {
            status.message = "No se pudo abrir \(url.lastPathComponent): \(error.localizedDescription)"
            return false
        }
    }

    private func start() {
        guard target != nil else { status.message = "Conecta primero el piano"; return }
        guard !events.isEmpty else { status.message = "Elige una pieza de la lista"; return }
        guard status.play != .playing else { return }
        halt()
        status.message = ""
        guard send(pedals.filter { $0.value > 0 }.map { [0xB0, UInt8($0.key), UInt8($0.value)] }) else {
            return fail()
        }
        status.play = .playing
        base = now() - status.position
        step()
    }

    private func step() {
        guard status.play == .playing else { return }
        var t = now() - base
        if index < events.count, t - events[index].time > 0.5 {
            // Tras un atasco se sigue desde aquí, sin soltar una ráfaga de notas.
            base += t - events[index].time
            t = events[index].time
        }
        var messages: [[UInt8]] = []
        while index < events.count, events[index].time <= t {
            let e = events[index]
            index += 1
            switch e.kind {
            case .on: messages.append([0x90, UInt8(e.number), UInt8(shape(e.value, volume: volume, mode: mode))])
            case .off: messages.append([0x80, UInt8(e.number), 0])
            case .pedal:
                messages.append([0xB0, UInt8(e.number), UInt8(e.value)])
                pedals[e.number] = e.value
            }
        }
        status.position = t
        guard messages.isEmpty || send(messages) else { return fail() }
        guard index < events.count else { return finish() }
        if t - lastPublish > 0.5 || t < lastPublish {
            lastPublish = t
            changed()
        }
        after(min(max(0, events[index].time - (now() - base)), 0.25)) { $0.step() }
    }

    private func finish() {
        stopMusic()
        if follow, let song = status.song, let i = playlist.firstIndex(of: song), i + 1 < playlist.count {
            status.queued = true
            after(3) { engine in
                engine.advance(1)
                engine.changed()
            }
        }
        changed()
    }

    private func advance(_ by: Int) {
        guard !playlist.isEmpty else { return }
        let going = status.queued || status.play == .playing
        let i = status.song.flatMap { playlist.firstIndex(of: $0) }.map { $0 + by } ?? 0
        stopMusic()
        if load(playlist[(i + playlist.count) % playlist.count]), going { start() }
    }

    private func pause(message: String) {
        halt()
        if status.play == .playing { status.play = .paused }
        _ = release()
        status.message = message
    }

    private func fail() {
        pause(message: "La reproducción se detuvo: el piano no respondió")
        changed()
    }

    private func stopMusic() {
        halt()
        status.play = .stopped
        rewind()
        _ = release()
    }

    private func halt() {
        timer?.cancel()
        timer = nil
        status.queued = false
    }

    private func rewind() {
        (index, status.position, lastPublish, pedals) = (0, 0, 0, [:])
    }

    private func after(_ seconds: Double, _ work: @escaping (Engine) -> Void) {
        timer?.cancel()
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(deadline: .now() + seconds, leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in
            if let self { work(self) }
        }
        self.timer = timer
        timer.resume()
    }

    private func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    private func changed() { publish(status) }
}
