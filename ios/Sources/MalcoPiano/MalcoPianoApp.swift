import CoreAudioKit
import PianoCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct MalcoPianoApp: App {
    @StateObject private var player = Player()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            MainView()
                .environmentObject(player)
                .preferredColorScheme(.dark)
                .tint(.brass)
                .onChange(of: phase) { _, phase in
                    if phase == .background { player.leaveScreen() }
                    if phase == .active { player.engine.refreshDevices() }
                }
        }
    }
}

extension Color {
    static let brass = Color(red: 0.85, green: 0.69, blue: 0.40)
    static let lacquer = Color(red: 0.07, green: 0.06, blue: 0.06)
    static let panel = Color(red: 0.13, green: 0.115, blue: 0.11)
    static let halt = Color(red: 0.74, green: 0.16, blue: 0.14)
}

struct MainView: View {
    @EnvironmentObject private var player: Player
    @State private var settings = false

    var body: some View {
        GeometryReader { space in
            let wide = space.size.width > 760
            let layout = wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                VStack(spacing: 0) {
                    ConnectionBar(settings: $settings)
                    Notice()
                    SongList()
                }
                Controls()
                    .frame(width: wide ? 380 : nil)
                    .frame(maxHeight: wide ? .infinity : nil)
                    .background(Color.panel.ignoresSafeArea())
            }
        }
        .background(Color.lacquer.ignoresSafeArea())
        .sheet(isPresented: $settings) { SettingsView() }
    }
}

private struct ConnectionBar: View {
    @EnvironmentObject private var player: Player
    @Binding var settings: Bool
    @State private var pairing = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: player.status.device == nil ? "pianokeys" : "checkmark.circle.fill")
                .foregroundStyle(player.status.device == nil ? Color.secondary : Color.brass)
                .accessibilityHidden(true)
            Text(player.status.device ?? "Piano sin conectar").font(.headline).lineLimit(1)
            Spacer()
            Button(player.status.device == nil ? "Conectar" : "Cambiar") { pairing = true }
                .buttonStyle(.bordered)
            Button("Ajustes", systemImage: "slider.horizontal.3") { settings = true }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
        }
        .controlSize(.large)
        .padding()
        .sheet(isPresented: $pairing, onDismiss: player.engine.refreshDevices) { PairingView() }
    }
}

private struct Notice: View {
    @EnvironmentObject private var player: Player

    var body: some View {
        let text = [player.status.message, player.notice].filter { !$0.isEmpty }.joined(separator: "\n")
        if !text.isEmpty {
            Text(text)
                .font(.callout.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(Color.brass.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal)
                .onTapGesture { player.notice = "" }
        }
    }
}

private struct SongList: View {
    @EnvironmentObject private var player: Player
    @State private var search = ""
    @State private var importing = false

    private var shown: [Piece] {
        let inSection = player.pieces.filter { $0.section == player.section }
        return search.isEmpty ? inSection : inSection.filter {
            $0.title.localizedStandardContains(search) || $0.album.localizedStandardContains(search)
        }
    }

    private var albums: [(name: String, pieces: [Piece])] {
        var order: [String] = []
        var groups: [String: [Piece]] = [:]
        for piece in shown {  // shown ya viene ordenado por álbum
            if groups[piece.album] == nil { order.append(piece.album) }
            groups[piece.album, default: []].append(piece)
        }
        return order.map { ($0, groups[$0]!) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Buscar pieza", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                Button("Importar MIDI") { importing = true }.buttonStyle(.bordered)
            }
            .padding()
            if player.sectionNames.count > 1 {
                Picker("Sección", selection: $player.section) {
                    ForEach(player.sectionNames, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
            }
            List { ForEach(albums, id: \.name) { album in Section { ForEach(album.pieces) { piece in
                let current = player.status.song == piece.url
                Button { player.open(piece) } label: {
                    HStack {
                        Text(piece.title)
                            .fontWeight(current ? .semibold : .regular)
                            .foregroundStyle(current ? Color.brass : Color.primary)
                        Spacer()
                        if current, player.status.play == .playing {
                            Image(systemName: "speaker.wave.2.fill")
                                .foregroundStyle(Color.brass)
                                .accessibilityLabel("Sonando")
                        }
                    }
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
                }
                .listRowBackground(Color.clear)
                .swipeActions {
                    if piece.imported {
                        Button("Borrar", role: .destructive) { player.delete(piece) }
                    }
                }
            } } header: { if !album.name.isEmpty { Text(album.name) } } } }
            .listStyle(.plain)
            .overlay {
                if shown.isEmpty { ContentUnavailableView.search(text: search) }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.midi], allowsMultipleSelection: true) {
            switch $0 {
            case .success(let urls): player.add(urls)
            case .failure(let error): player.notice = error.localizedDescription
            }
        }
    }
}

private struct Controls: View {
    @EnvironmentObject private var player: Player

    private var volumeText: String {
        player.volume.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "es_ES"))) + " %"
    }

    var body: some View {
        let status = player.status
        VStack(spacing: 22) {
            VStack(spacing: 6) {
                Text(status.song?.deletingPathExtension().lastPathComponent ?? "Elige una pieza")
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                ProgressView(value: min(status.position, status.duration), total: max(status.duration, 1))
                Text(status.queued ? "Enseguida, la siguiente" : "\(clock(status.position)) de \(clock(status.duration))")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 28) {
                icon("Anterior", "backward.fill") { player.engine.skip(-1) }
                Button { player.engine.toggle() } label: {
                    Image(systemName: status.play == .playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 34))
                        .frame(width: 84, height: 84)
                        .background(Color.brass, in: Circle())
                        .foregroundStyle(Color.lacquer)
                }
                .accessibilityLabel(status.play == .playing ? "Pausar" : "Tocar")
                icon("Siguiente", "forward.fill") { player.engine.skip(1) }
            }
            VStack(spacing: 10) {
                Text(volumeText)
                    .font(.system(size: 60, weight: .light).monospacedDigit())
                    .contentTransition(.numericText())
                    .accessibilityLabel("Volumen \(volumeText)")
                HStack(spacing: 12) {
                    step("Más suave", up: false)
                    step("Más fuerte", up: true)
                }
                Picker("Modo", selection: Binding(get: { player.mode }, set: { player.setMode($0) })) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Button(role: .destructive) { player.engine.emergency() } label: {
                Text("Parada de emergencia")
                    .font(.title3.weight(.bold))
                    .frame(maxWidth: .infinity, minHeight: 68)
                    .background(Color.halt, in: RoundedRectangle(cornerRadius: 14))
                    .foregroundStyle(.white)
            }
        }
        .buttonStyle(.plain)
        .padding(24)
    }

    private func step(_ title: String, up: Bool) -> some View {
        Button { player.setVolume(volumeStep(player.volume, up: up)) } label: {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func icon(_ title: String, _ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.title2).frame(width: 60, height: 60).contentShape(Rectangle())
        }
        .accessibilityLabel(title)
    }

    private func clock(_ seconds: Double) -> String {
        String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }
}

private struct PairingView: View {
    @EnvironmentObject private var player: Player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Disponibles") {
                    if player.status.devices.isEmpty {
                        Text("Ninguno todavía").foregroundStyle(.secondary)
                    }
                    ForEach(player.status.devices) { device in
                        Button {
                            player.engine.choose(device)
                            dismiss()
                        } label: {
                            HStack {
                                Text(device.name)
                                Spacer()
                                if device.name == player.status.device { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
                Section {
                    NavigationLink("Buscar por Bluetooth") {
                        BluetoothList().navigationTitle("Bluetooth").ignoresSafeArea(edges: .bottom)
                    }
                } footer: {
                    Text("Cierra antes PianoDisc y DiskPiano. Toca el Prodigy hasta que diga que está conectado.")
                }
            }
            .navigationTitle("Piano")
            .toolbar { Button("Listo") { dismiss() } }
        }
    }
}

/// La lista de Bluetooth MIDI de Apple, la misma que muestra DiskPiano.
private struct BluetoothList: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> CABTMIDICentralViewController { CABTMIDICentralViewController() }
    func updateUIViewController(_ controller: CABTMIDICentralViewController, context: Context) {}
}

private struct SettingsView: View {
    @EnvironmentObject private var player: Player
    @Environment(\.dismiss) private var dismiss

    private var credits: String {
        let url = resourceBundle.resourceURL?.appendingPathComponent("Musica/CREDITOS.txt")
        return url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    var body: some View {
        NavigationStack {
            Form {
                Toggle("Al terminar, seguir con la siguiente", isOn: $player.follow)
                Section {
                    Toggle("Tocar también Fa6 y Fa♯6", isOn: $player.playAllKeys)
                } footer: {
                    Text("Déjalo apagado hasta que el técnico ajuste esas teclas. Se aplica a la próxima pieza que abras.")
                }
                Section("Música incluida") { Text(credits).font(.footnote).textSelection(.enabled) }
            }
            .navigationTitle("Ajustes")
            .toolbar { Button("Listo") { dismiss() } }
        }
    }
}
