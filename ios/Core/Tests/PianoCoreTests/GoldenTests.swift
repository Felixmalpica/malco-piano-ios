import XCTest
@testable import PianoCore

/// Compara con lo que calcula el motor de Python ya validado en el piano (ios/golden.py).
final class GoldenTests: XCTestCase {
    struct Golden: Decodable {
        let duration: Double
        let events: [[Double]]
    }

    private func songs() throws -> [URL] {
        let folder = Bundle.module.resourceURL!.appendingPathComponent("Golden")
        let all = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let songs = all.filter { $0.pathExtension == "mid" }
        XCTAssertGreaterThan(songs.count, 3)
        return songs
    }

    func testMatchesPython() throws {
        for url in try songs() {
            let name = url.lastPathComponent
            let song = try Song(Data(contentsOf: url))
            let json = url.deletingPathExtension().appendingPathExtension("json")
            let golden = try JSONDecoder().decode(Golden.self, from: Data(contentsOf: json))
            let events = PianoCore.perform(song)
            XCTAssertEqual(song.duration, golden.duration, accuracy: 0.001, name)
            XCTAssertEqual(events.count, golden.events.count, name)
            for (e, g) in zip(events, golden.events) {
                let soft = e.kind == .on ? shape(e.value, volume: 0.5, mode: .nocturno) : e.value
                let loud = e.kind == .on ? shape(e.value, volume: 15, mode: .ambiente) : e.value
                let expected: [Int] = g.dropFirst().map { Int($0) }
                XCTAssertEqual(e.time, g[0], accuracy: 0.001, name)
                XCTAssertEqual([e.kind.rawValue, e.number, soft, loud], expected, name)
            }
        }
    }

    func testEveryKeyIsReleased() throws {
        for url in try songs() {
            var down: Set<Int> = []
            for e in PianoCore.perform(try Song(Data(contentsOf: url)), skipping: clashingKeys) where e.kind != .pedal {
                XCTAssertFalse(clashingKeys.contains(e.number))
                if e.kind == .on {
                    XCTAssertTrue(down.insert(e.number).inserted)
                } else {
                    XCTAssertNotNil(down.remove(e.number))
                }
            }
            XCTAssertTrue(down.isEmpty)
        }
    }

    func testDamagedFilesThrow() throws {
        let data = try Data(contentsOf: try songs()[0])
        for cut in 0..<min(600, data.count - 1) {
            XCTAssertThrowsError(try Song(data.prefix(cut)))
        }
        XCTAssertThrowsError(try Song(Data("no es música".utf8)))
    }

    func testMusicStartsTogether() {
        // Las notas van 0,2 s por delante: al principio la música espera; a mitad, retrocede.
        XCTAssertEqual(musicStart(position: 0, ahead: 0.2).offset, 0)
        XCTAssertEqual(musicStart(position: 0, ahead: 0.2).wait, 0.2, accuracy: 1e-9)
        XCTAssertEqual(musicStart(position: 60, ahead: 0.2).offset, 59.8, accuracy: 1e-9)
        XCTAssertEqual(musicStart(position: 60, ahead: 0.2).wait, 0)
        // Un altavoz Bluetooth lento pide adelantar la música.
        XCTAssertEqual(musicStart(position: 0, ahead: -0.1).offset, 0.1, accuracy: 1e-9)
    }

    func testVolume() {
        XCTAssertEqual(shape(127, volume: 0, mode: .nocturno), 1)
        XCTAssertEqual(shape(127, volume: 100, mode: .nocturno), 40)
        XCTAssertEqual(volumeStep(0.5, up: false), 0)
        XCTAssertEqual(volumeStep(0, up: false), 0)
        XCTAssertEqual(volumeStep(5, up: false), 4.5)
        XCTAssertEqual(volumeStep(5, up: true), 6)
        XCTAssertEqual(volumeStep(98, up: true), 100)
    }
}
