import Foundation

public struct Event: Equatable {
    public enum Kind: Int { case off, pedal, on }  // a igual tiempo, primero se suelta
    public var time: Double
    public var kind: Kind
    public var number, value: Int
}

/// Fa6 y Fa♯6 se empujan entre sí con el servo en este piano, hasta que lo ajuste el técnico.
public let clashingKeys: Set<Int> = [89, 90]

private let sameStrike = 0.03  // dos pistas tocando la misma tecla a la vez son un solo golpe físico
private let gap = 0.04
private let maxHold = 30.0

/// Eventos ordenados en un solo canal. Cada tecla se suelta antes de volver a golpearse
/// y nada queda sin cierre.
public func perform(_ song: Song, skipping: Set<Int> = []) -> [Event] {
    var byKey: [Int: [Note]] = [:]
    for note in song.notes where note.channel != Song.drums && !skipping.contains(note.key) {
        var strikes = byKey[note.key] ?? []
        if var last = strikes.last, note.start - last.start < sameStrike {
            last.end = max(last.end, note.end)
            last.velocity = max(last.velocity, note.velocity)
            strikes[strikes.count - 1] = last
        } else {
            strikes.append(note)
        }
        byKey[note.key] = strikes
    }
    var events: [Event] = []
    for (key, strikes) in byKey {
        for (i, strike) in strikes.enumerated() {
            var end = max(strike.end, strike.start + 0.01)
            if i + 1 < strikes.count {
                let next = strikes[i + 1].start
                end = min(end, next - min(gap, (next - strike.start) / 2))
            }
            end = min(end, strike.start + maxHold)
            events.append(Event(time: strike.start, kind: .on, number: key, value: strike.velocity))
            events.append(Event(time: end, kind: .off, number: key, value: 0))
        }
    }
    // Un solo mecanismo por pedal: manda el canal que más lo pisa.
    var held: [Int: [Int: Int]] = [:]
    var sent: [Int: Int] = [:]
    for p in song.pedals where p.channel != Song.drums {
        held[p.control, default: [:]][p.channel] = p.value
        let value = held[p.control]?.values.max() ?? 0
        if sent[p.control] != value {
            sent[p.control] = value
            events.append(Event(time: p.time, kind: .pedal, number: p.control, value: value))
        }
    }
    events.sort { (a: Event, b: Event) -> Bool in
        (a.time, a.kind.rawValue, a.number, a.value) < (b.time, b.kind.rawValue, b.number, b.value)
    }
    return events
}

public enum Mode: String, CaseIterable, Identifiable {
    case nocturno = "Nocturno", cena = "Cena", ambiente = "Ambiente"
    public var id: Self { self }
    public var volume: Double { self == .nocturno ? 0.5 : self == .cena ? 3 : 15 }
    var compression: Double { self == .ambiente ? 20 : 0 }
    var ceiling: Int { self == .ambiente ? 70 : 40 }
}

/// Velocidad que se envía al piano. Al bajar el volumen se estrecha la expresión,
/// pero nunca baja de 1, la mínima de MIDI: 0 % no es silencio.
public func shape(_ velocity: Int, volume: Double, mode: Mode) -> Int {
    let v = 64 + Double(velocity - 64) * (1 - mode.compression / 100)
    let out = 1 + max(0, v - 1) * (volume / 100)
    return max(1, min(mode.ceiling, Int(out.rounded(.toNearestOrEven))))
}

/// Por dónde empieza la música y cuánto espera, para que suene a la vez que las teclas.
/// `ahead`: segundos que las notas van por delante del archivo de música.
public func musicStart(position: Double, ahead: Double) -> (offset: Double, wait: Double) {
    let offset = position - ahead
    return (max(0, offset), max(0, -offset))
}

/// Pasos finos abajo, donde se usa en las cenas.
public func volumeStep(_ volume: Double, up: Bool) -> Double {
    let step: Double
    if volume < 5 || (volume == 5 && !up) {
        step = 0.5
    } else if volume < 20 || (volume == 20 && !up) {
        step = 1
    } else {
        step = 5
    }
    return max(0, min(100, volume + (up ? step : -step)))
}
