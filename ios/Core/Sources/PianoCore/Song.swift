import Foundation

// Traducción de piano/midi.py. GoldenTests compara ambos: si cambia uno, cambia el otro.

public struct Note: Equatable {
    public var start, end: Double
    public var channel, key, velocity: Int
}

public struct Pedal: Equatable {
    public var time: Double
    public var channel, control, value: Int
}

public enum MidiError: LocalizedError {
    case damaged, unsupported

    public var errorDescription: String? {
        switch self {
        case .damaged: "El archivo no es un MIDI válido"
        case .unsupported: "Este tipo de MIDI no es compatible"
        }
    }
}

public struct Song {
    public static let keys = 21...108
    public static let pedalControls = [64, 66, 67]  // sustain, sostenuto, una corda
    static let drums = 9

    public var notes: [Note] = []
    public var pedals: [Pedal] = []
    public var duration = 0.0

    public init(_ data: Data) throws {
        var reader = Reader(bytes: [UInt8](data))
        guard try reader.tag() == "MThd" else { throw MidiError.damaged }
        let headerSize = try reader.int(4)
        let headerEnd = reader.at + headerSize
        let type = try reader.int(2)
        let count = try reader.int(2)
        let division = try reader.int(2)
        guard type < 2, division > 0, division < 0x8000 else { throw MidiError.unsupported }
        reader.at = headerEnd

        var messages: [Timed] = []
        for _ in 0..<count { try reader.track(into: &messages) }
        // El orden de llegada desempata, como en mido.
        let sorted = messages.enumerated().sorted {
            ($0.element.tick, $0.offset) < ($1.element.tick, $1.offset)
        }

        var open: [Int: [(start: Double, velocity: Int, loud: Int)]] = [:]
        var volume = [Int](repeating: 100, count: 16)
        var expression = [Int](repeating: 127, count: 16)
        var raw: [(note: Note, loud: Int)] = []
        var tempo = 500_000, tick = 0, t = 0.0
        for (_, m) in sorted {
            if m.tick > tick {
                let scale = Double(tempo) * 1e-6 / Double(division)
                t += Double(m.tick - tick) * scale
            }
            tick = m.tick
            if m.status == 0xFF {
                tempo = m.a
                continue
            }
            let channel = m.status & 0x0F
            let id = channel << 8 | m.a
            switch m.status & 0xF0 {
            case 0x90 where m.b > 0:
                if Self.keys.contains(m.a) {
                    open[id, default: []].append((t, m.b, volume[channel] * expression[channel]))
                }
            case 0x80, 0x90:
                if var pending = open[id], !pending.isEmpty {
                    let p = pending.removeFirst()
                    open[id] = pending
                    raw.append((Note(start: p.start, end: t, channel: channel, key: m.a, velocity: p.velocity), p.loud))
                }
            case 0xB0 where m.a == 7: volume[channel] = m.b
            case 0xB0 where m.a == 11: expression[channel] = m.b
            case 0xB0 where Self.pedalControls.contains(m.a):
                pedals.append(Pedal(time: t, channel: channel, control: m.a, value: m.b))
            default: break
            }
        }
        for (id, pending) in open {
            for p in pending {
                raw.append((Note(start: p.start, end: t, channel: id >> 8, key: id & 0xFF, velocity: p.velocity), p.loud))
            }
        }
        // El piano solo atiende a la velocidad, así que CC7 y CC11 del archivo se funden en ella.
        let loudest = raw.filter { $0.note.channel != Self.drums }.map { $0.loud }.max() ?? 0
        let top = Double(max(1, loudest))
        notes = raw.map { item in
            var note = item.note
            let scaled = (Double(note.velocity * item.loud) / top).rounded(.toNearestOrEven)
            note.velocity = max(1, min(127, Int(scaled)))
            return note
        }
        notes.sort { (a: Note, b: Note) -> Bool in
            (a.start, a.end, a.channel, a.key, a.velocity) < (b.start, b.end, b.channel, b.key, b.velocity)
        }
        duration = t
    }
}

/// `status` 0xFF es un cambio de tempo, con los microsegundos en `a`.
private struct Timed {
    var tick, status, a, b: Int
}

private struct Reader {
    let bytes: [UInt8]
    var at = 0

    init(bytes: [UInt8]) { self.bytes = bytes }

    mutating func byte() throws -> Int {
        guard at < bytes.count else { throw MidiError.damaged }
        defer { at += 1 }
        return Int(bytes[at])
    }

    mutating func int(_ size: Int) throws -> Int {
        var value = 0
        for _ in 0..<size {
            let b = try byte()
            value = value << 8 | b
        }
        return value
    }

    mutating func tag() throws -> String {
        guard at + 4 <= bytes.count else { throw MidiError.damaged }
        defer { at += 4 }
        return String(decoding: bytes[at..<at + 4], as: UTF8.self)
    }

    mutating func variable() throws -> Int {
        var value = 0
        for _ in 0..<4 {
            let b = try byte()
            value = value << 7 | (b & 0x7F)
            if b < 0x80 { return value }
        }
        throw MidiError.damaged
    }

    mutating func data() throws -> Int {
        let b = try byte()
        return min(127, b)
    }

    mutating func track(into out: inout [Timed]) throws {
        while try tag() != "MTrk" {  // bloques ajenos al estándar
            let size = try int(4)
            at += size
        }
        let size = try int(4)
        let end = at + size
        guard end <= bytes.count else { throw MidiError.damaged }
        var tick = 0, running = 0
        while at < end {
            let delta = try variable()
            tick += delta
            var status = running
            if at < bytes.count, bytes[at] >= 0x80 { status = try byte() }
            switch status {
            case 0xFF:
                let kind = try byte()
                let length = try variable()
                let next = at + length
                guard next <= end else { throw MidiError.damaged }
                if kind == 0x51, length == 3 {
                    let tempo = try int(3)
                    out.append(Timed(tick: tick, status: 0xFF, a: tempo, b: 0))
                }
                // El final de pista cuenta para la duración.
                if kind == 0x2F { out.append(Timed(tick: tick, status: 0, a: 0, b: 0)) }
                at = next
            case 0xF0, 0xF7:
                let length = try variable()
                at += length
            case 0x80...0xEF:
                running = status
                let a = try data()
                let b = (0xC0...0xDF).contains(status) ? 0 : try data()
                out.append(Timed(tick: tick, status: status, a: a, b: b))
            default:
                throw MidiError.damaged
            }
        }
        at = end
    }
}
