import AVKit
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
                .tint(.moon)
                .onChange(of: phase) { _, phase in
                    if phase == .background { player.leaveScreen() }
                    if phase == .active { player.engine.refreshDevices() }
                }
        }
    }
}

/// Sala de conciertos de noche: azul medianoche, marfil de las teclas y luz de luna.
extension Color {
    static let ink = Color(red: 0.055, green: 0.086, blue: 0.149)
    static let surface = Color(red: 0.094, green: 0.137, blue: 0.231)
    static let ivory = Color(red: 0.957, green: 0.937, blue: 0.902)
    static let moon = Color(red: 0.561, green: 0.706, blue: 1.0)
    static let halt = Color(red: 0.86, green: 0.22, blue: 0.24)
}

struct MainView: View {
    @State private var tab = Tab.music

    enum Tab { case music, playing, piano }

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack { MusicView() }
                .safeAreaInset(edge: .bottom) { NowPlayingBar { tab = .playing } }
                .tabItem { Label("Música", systemImage: "music.note.list") }
                .tag(Tab.music)
            PlayerView()
                .tabItem { Label("Reproduciendo", systemImage: "play.circle.fill") }
                .tag(Tab.playing)
            PianoView()
                .tabItem { Label("Piano", systemImage: "pianokeys") }
                .tag(Tab.piano)
        }
    }
}

// MARK: - Música

/// Un álbum dentro de una sección. Las piezas se leen siempre del reproductor.
struct AlbumRef: Hashable, Identifiable {
    let section: String
    let name: String
    var id: String { section + "/" + name }
    var title: String { name.isEmpty ? "Sin álbum" : name }
}

private struct MusicView: View {
    @EnvironmentObject private var player: Player
    @State private var search = ""
    @State private var importing = false
    @State private var connecting = false

    private var inSection: [Piece] { player.pieces.filter { $0.section == player.section } }

    private var found: [Piece] {
        inSection.filter { $0.title.localizedStandardContains(search) || $0.album.localizedStandardContains(search) }
    }

    private struct Entry: Identifiable {
        let ref: AlbumRef
        let count: Int
        var id: String { ref.id }
    }

    private var albums: [Entry] {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for piece in inSection {  // ya viene ordenado por álbum
            if counts[piece.album] == nil { order.append(piece.album) }
            counts[piece.album, default: 0] += 1
        }
        return order.map { Entry(ref: AlbumRef(section: player.section, name: $0), count: counts[$0]!) }
    }

    var body: some View {
        Group {
            if search.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Notice()
                        if player.sectionNames.count > 1 {
                            Picker("Sección", selection: $player.section) {
                                ForEach(player.sectionNames, id: \.self) { Text($0).tag($0) }
                            }
                            .pickerStyle(.segmented)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 210), spacing: 18)],
                                  alignment: .leading, spacing: 24) {
                            ForEach(albums) { album in
                                NavigationLink(value: album.ref) { AlbumTile(ref: album.ref, count: album.count) }
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding()
                }
                .overlay {
                    if inSection.isEmpty {
                        ContentUnavailableView("Sin música en esta sección", systemImage: "music.note",
                                               description: Text("Trae tus canciones de la PC o importa un MIDI."))
                    }
                }
            } else {
                List(found) { PieceRow(piece: $0, showAlbum: true) }
                    .listStyle(.plain)
                    .overlay { if found.isEmpty { ContentUnavailableView.search(text: search) } }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.ink.ignoresSafeArea())
        .navigationTitle(player.section)
        .navigationDestination(for: AlbumRef.self) { AlbumView(ref: $0) }
        .searchable(text: $search, prompt: "Buscar pieza o álbum")
        .toolbar {
            Button("Traer de la PC", systemImage: "arrow.down.circle") { connecting = true }
            Button("Importar MIDI", systemImage: "square.and.arrow.down") { importing = true }
        }
        .sheet(isPresented: $connecting) { SyncView() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.midi], allowsMultipleSelection: true) {
            switch $0 {
            case .success(let urls): player.add(urls)
            case .failure(let error): player.notice = error.localizedDescription
            }
        }
    }
}

private struct SyncView: View {
    @EnvironmentObject private var player: Player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Dirección de la PC", text: $player.pc)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Traer canciones") { Task { await player.sync() } }
                        .disabled(player.syncing != nil || player.pc.isEmpty)
                } footer: {
                    Text("Es la misma dirección que abres en Safari. Tailscale debe estar conectado. Después las canciones se tocan sin la PC.")
                }
                if let step = player.syncing {
                    HStack(spacing: 12) { ProgressView(); Text(step) }
                } else if !player.notice.isEmpty {
                    Text(player.notice)
                }
            }
            .navigationTitle("Traer de la PC")
            .toolbar { Button("Listo") { dismiss() } }
        }
    }
}

private struct AlbumTile: View {
    let ref: AlbumRef
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Sleeve(title: ref.title)
            Text(count == 1 ? "1 pieza" : "\(count) piezas")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Funda de disco generada a partir del nombre: siempre el mismo color para el mismo álbum.
struct Sleeve: View {
    let title: String
    var showTitle = true

    var body: some View {
        let hue = Self.hue(title)
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [Color(hue: hue, saturation: 0.5, brightness: 0.62),
                                    Color(hue: hue + 0.06, saturation: 0.75, brightness: 0.2)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Keys().opacity(0.16)
            if showTitle {
                Text(title)
                    .font(.system(.title3, design: .serif))
                    .foregroundStyle(Color.ivory)
                    .lineLimit(4)
                    .minimumScaleFactor(0.6)
                    .padding(14)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 10, y: 6)
    }

    /// Tonos fríos (verde azulado, azul, añil, violeta, ciruela): nunca cafés.
    static func hue(_ text: String) -> Double {
        var h: UInt32 = 2_166_136_261  // FNV-1a: hashValue cambia en cada arranque
        for u in text.unicodeScalars { h = (h ^ u.value) &* 16_777_619 }
        return 0.45 + Double(h % 1000) / 1000 * 0.42
    }
}

/// Una franja de teclado en la parte de arriba de la funda.
private struct Keys: View {
    var body: some View {
        Canvas { ctx, size in
            let n = 14
            let w = size.width / CGFloat(n)
            let h = size.height * 0.3
            for i in 0..<n {
                ctx.fill(Path(CGRect(x: CGFloat(i) * w + 0.5, y: 0, width: w - 1, height: h)), with: .color(.white))
            }
            for i in 0..<(n - 1) where [0, 1, 3, 4, 5].contains(i % 7) {
                ctx.fill(Path(CGRect(x: CGFloat(i + 1) * w - w * 0.3, y: 0, width: w * 0.6, height: h * 0.62)),
                         with: .color(.black))
            }
        }
        .accessibilityHidden(true)
    }
}

private struct AlbumView: View {
    @EnvironmentObject private var player: Player
    let ref: AlbumRef

    private var pieces: [Piece] { player.pieces.filter { $0.section == ref.section && $0.album == ref.name } }

    var body: some View {
        List {
            Section {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .bottom, spacing: 24) {
                        Sleeve(title: ref.title, showTitle: false).frame(width: 200)
                        header
                    }
                    VStack(alignment: .leading, spacing: 16) {
                        Sleeve(title: ref.title, showTitle: false).frame(width: 160)
                        header
                    }
                }
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            Section {
                ForEach(Array(pieces.enumerated()), id: \.element.id) { index, piece in
                    PieceRow(piece: piece, number: index + 1)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.ink.ignoresSafeArea())
        .navigationTitle(ref.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(ref.title).font(.system(.largeTitle, design: .serif)).lineLimit(3).minimumScaleFactor(0.6)
            Text("\(pieces.count) piezas en \(ref.section)").foregroundStyle(.secondary)
            Button {
                if let first = pieces.first { player.open(first) }
            } label: {
                Label("Tocar el álbum", systemImage: "play.fill").font(.headline).padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(Color.ink)
            .disabled(pieces.isEmpty)
        }
    }
}

private struct PieceRow: View {
    @EnvironmentObject private var player: Player
    let piece: Piece
    var number: Int?
    var showAlbum = false

    var body: some View {
        let current = player.status.song == piece.url
        Button { player.open(piece) } label: {
            HStack(spacing: 14) {
                Group {
                    if current, player.status.play == .playing {
                        Image(systemName: "speaker.wave.2.fill").foregroundStyle(Color.moon).accessibilityLabel("Sonando")
                    } else {
                        Text(number.map { String($0) } ?? "").foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(piece.title)
                        .fontWeight(current ? .semibold : .regular)
                        .foregroundStyle(current ? Color.moon : Color.ivory)
                    if showAlbum, !piece.album.isEmpty {
                        Text(piece.album).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.clear)
        .swipeActions {
            if piece.imported {
                Button("Borrar", role: .destructive) { player.delete(piece) }
            }
        }
    }
}

/// Barra fija abajo de Música: qué suena, tocar o pausar, y la parada de emergencia siempre a mano.
private struct NowPlayingBar: View {
    @EnvironmentObject private var player: Player
    var open: () -> Void

    var body: some View {
        let status = player.status
        if let song = status.song {
            let title = song.deletingPathExtension().lastPathComponent
            HStack(spacing: 12) {
                Button(action: open) {
                    HStack(spacing: 12) {
                        Sleeve(title: player.album(of: song), showTitle: false).frame(width: 44)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            ProgressView(value: min(status.position, status.duration), total: max(status.duration, 1))
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Abrir reproductor, \(title)")
                Button { player.engine.toggle() } label: {
                    Image(systemName: status.play == .playing ? "pause.fill" : "play.fill")
                        .font(.title2).frame(width: 48, height: 48)
                }
                .accessibilityLabel(status.play == .playing ? "Pausar" : "Tocar")
                Button { player.engine.emergency() } label: {
                    Image(systemName: "stop.fill")
                        .font(.title3).frame(width: 48, height: 48)
                        .background(Color.halt, in: Circle())
                        .foregroundStyle(.white)
                }
                .accessibilityLabel("Parada de emergencia")
            }
            .buttonStyle(.plain)
            .padding(10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.horizontal)
            .padding(.bottom, 6)
        }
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
                .background(Color.moon.opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
                .onTapGesture { player.notice = "" }
        }
    }
}

// MARK: - Reproduciendo

private struct PlayerView: View {
    @EnvironmentObject private var player: Player

    private var volumeText: String {
        player.volume.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "es_ES"))) + " %"
    }

    var body: some View {
        let status = player.status
        ScrollView {
            VStack(spacing: 26) {
                Notice()
                Sleeve(title: status.song.map { player.album(of: $0) } ?? "MALCO Piano", showTitle: false)
                    .frame(maxWidth: 300)
                VStack(spacing: 8) {
                    Text(status.song?.deletingPathExtension().lastPathComponent ?? "Elige una pieza en Música")
                        .font(.system(.title2, design: .serif))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                    if let song = status.song, !player.album(of: song).isEmpty {
                        Text(player.album(of: song)).foregroundStyle(.secondary)
                    }
                    ProgressView(value: min(status.position, status.duration), total: max(status.duration, 1))
                        .padding(.top, 6)
                    Text(status.queued ? "Enseguida, la siguiente" : "\(clock(status.position)) de \(clock(status.duration))")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 32) {
                    icon("Anterior", "backward.fill") { player.engine.skip(-1) }
                    Button { player.engine.toggle() } label: {
                        Image(systemName: status.play == .playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 34))
                            .frame(width: 84, height: 84)
                            .background(Color.ivory, in: Circle())
                            .foregroundStyle(Color.ink)
                    }
                    .accessibilityLabel(status.play == .playing ? "Pausar" : "Tocar")
                    icon("Siguiente", "forward.fill") { player.engine.skip(1) }
                }
                VStack(spacing: 12) {
                    Text("Teclas").font(.headline)
                    Text(volumeText)
                        .font(.system(size: 56, weight: .light, design: .serif).monospacedDigit())
                        .contentTransition(.numericText())
                        .accessibilityLabel("Volumen de las teclas \(volumeText)")
                    HStack(spacing: 12) {
                        step("Más suave", up: false)
                        step("Más fuerte", up: true)
                    }
                    Picker("Modo", selection: Binding(get: { player.mode }, set: { player.setMode($0) })) {
                        ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                .padding(18)
                .background(Color.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                if status.hasMusic {
                    VStack(spacing: 12) {
                        HStack {
                            Text("Música").font(.headline)
                            Spacer()
                            Text(player.musicVolume.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                            Output().frame(width: 44, height: 44)
                        }
                        Slider(value: $player.musicVolume, in: 0...1) { Text("Volumen de la música") }
                        HStack {
                            Text("Adelanto de las teclas").foregroundStyle(.secondary)
                            Spacer()
                            Stepper("\(Int((player.lead * 1000).rounded())) ms", value: $player.lead, in: -0.5...1, step: 0.02)
                                .monospacedDigit()
                                .fixedSize()
                        }
                        Text("Si la tecla suena tarde, sube el adelanto. El cambio entra en pocos segundos.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .padding(18)
                    .background(Color.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                Button(role: .destructive) { player.engine.emergency() } label: {
                    Text("Parada de emergencia")
                        .font(.title3.weight(.bold))
                        .frame(maxWidth: .infinity, minHeight: 64)
                        .background(Color.halt, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .foregroundStyle(.white)
                }
            }
            .buttonStyle(.plain)
            .padding(24)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(Color.ink.ignoresSafeArea())
    }

    private func step(_ title: String, up: Bool) -> some View {
        Button { player.setVolume(volumeStep(player.volume, up: up)) } label: {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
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

/// El botón de Apple para elegir por dónde suena la música.
private struct Output: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = UIColor(Color.ivory)
        view.activeTintColor = UIColor(Color.moon)
        return view
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

// MARK: - Piano

private struct PianoView: View {
    @EnvironmentObject private var player: Player
    @State private var pairing = false

    private var credits: String {
        let url = musicBundle.resourceURL?.appendingPathComponent("Musica/CREDITOS.txt")
        return url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: player.status.device == nil ? "pianokeys" : "checkmark.circle.fill")
                            .foregroundStyle(player.status.device == nil ? Color.secondary : Color.moon)
                            .accessibilityHidden(true)
                        Text(player.status.device ?? "Piano sin conectar").font(.headline)
                        Spacer()
                        Button(player.status.device == nil ? "Conectar" : "Cambiar") { pairing = true }
                            .buttonStyle(.bordered)
                    }
                    if !player.status.message.isEmpty { Text(player.status.message).foregroundStyle(.secondary) }
                } header: {
                    Text("Conexión")
                }
                Section("Reproducción") {
                    Toggle("Al terminar, seguir con la siguiente", isOn: $player.follow)
                }
                Section {
                    Toggle("Tocar también Fa6 y Fa♯6", isOn: $player.playAllKeys)
                } footer: {
                    Text("Déjalo apagado hasta que el técnico ajuste esas teclas. Se aplica a la próxima pieza que abras.")
                }
                Section("Música incluida") { Text(credits).font(.footnote).textSelection(.enabled) }
            }
            .scrollContentBackground(.hidden)
            .background(Color.ink.ignoresSafeArea())
            .navigationTitle("Piano")
        }
        .sheet(isPresented: $pairing, onDismiss: player.engine.refreshDevices) { PairingView() }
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
