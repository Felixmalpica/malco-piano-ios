import CoreMIDI
import Foundation

struct MidiDevice: Identifiable, Equatable {
    let id: MIDIUniqueID
    let name: String
    let endpoint: MIDIEndpointRef
}

/// Salida MIDI del iPad. Sirve igual por Bluetooth que por cable.
final class MidiOut {
    var onChange: (() -> Void)?
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()

    /// Crear en el hilo principal: CoreMIDI entrega ahí los avisos de conexión.
    init() {
        MIDIClientCreateWithBlock("MALCO Piano" as CFString, &client) { [weak self] message in
            switch message.pointee.messageID {
            case .msgSetupChanged, .msgObjectAdded, .msgObjectRemoved, .msgPropertyChanged: self?.onChange?()
            default: break
            }
        }
        MIDIOutputPortCreate(client, "Salida" as CFString, &port)
    }

    func devices() -> [MidiDevice] {
        (0..<MIDIGetNumberOfDestinations()).compactMap { index in
            let endpoint = MIDIGetDestination(index)
            var id = MIDIUniqueID(), offline = Int32(0)
            var name: Unmanaged<CFString>?
            guard endpoint != 0,
                  MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &id) == noErr,
                  MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &name) == noErr,
                  let name = name?.takeRetainedValue() as String? else { return nil }
            MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyOffline, &offline)
            return offline == 0 ? MidiDevice(id: id, name: name, endpoint: endpoint) : nil
        }
    }

    func send(_ messages: [[UInt8]], to endpoint: MIDIEndpointRef) -> Bool {
        let size = 1024, perList = 50  // 50 mensajes de 3 bytes caben con holgura
        let memory = UnsafeMutableRawPointer.allocate(
            byteCount: size, alignment: MemoryLayout<MIDIPacketList>.alignment)
        defer { memory.deallocate() }
        let list = memory.bindMemory(to: MIDIPacketList.self, capacity: 1)
        var sent = true
        for start in stride(from: 0, to: messages.count, by: perList) {
            var packet = MIDIPacketListInit(list)
            for message in messages[start..<min(start + perList, messages.count)] {
                packet = MIDIPacketListAdd(list, size, packet, 0, message.count, message)
            }
            if MIDISend(port, endpoint, list) != noErr { sent = false }
        }
        return sent
    }
}
