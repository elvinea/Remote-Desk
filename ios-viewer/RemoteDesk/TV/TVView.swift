import AVKit
import SwiftUI

/// Live TV, relayed by the Android box.
struct TVView: View {
    @EnvironmentObject private var store: HostStore
    @EnvironmentObject private var tv: TvClient
    @AppStorage("tv.hostId") private var chosenHostId = ""
    @AppStorage("tv.category") private var category = ""   // "" = all, "★" = favourites
    @State private var search = ""
    @State private var playing: TvChannel?

    private var boxes: [RemoteHost] { store.hosts.filter { $0.kind == .android } }
    private var box: RemoteHost? { boxes.first { $0.id == chosenHostId } ?? boxes.first }

    var body: some View {
        NavigationStack {
            Group {
                if let box {
                    content(box)
                        .onAppear { tv.connect(to: box) }
                } else {
                    placeholder("No box paired", "Pair your Android box on the Hosts tab first. TV is relayed through it.")
                }
            }
            .navigationTitle("TV")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { categoryMenu }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        if boxes.count > 1 {
                            Picker("Box", selection: $chosenHostId) {
                                ForEach(boxes) { Text($0.name).tag($0.id) }
                            }
                        }
                        Button { tv.reload() } label: { Label("Reload channels", systemImage: "arrow.clockwise") }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .onChange(of: chosenHostId) { _ in if let box { tv.connect(to: box) } }
        }
        .fullScreenCover(item: $playing) { channel in
            TVPlayerView(channel: channel)
                .environmentObject(tv)
        }
    }

    @ViewBuilder
    private func content(_ box: RemoteHost) -> some View {
        switch tv.state {
        case .idle, .connecting:
            ProgressView("Connecting to \(box.name)…")
        case let .failed(message):
            VStack(spacing: 16) {
                placeholder("Can't reach the box", message)
                Button("Try again") { tv.reload() }.buttonStyle(.borderedProminent)
            }
        case .ready:
            if tv.loadingList {
                ProgressView("Getting channels from the box…")
            } else if let error = tv.listError {
                VStack(spacing: 16) {
                    placeholder("No channels", error)
                    Button("Try again") { tv.reload() }.buttonStyle(.borderedProminent)
                }
            } else {
                channelList
            }
        }
    }

    private var filtered: [TvChannel] {
        var list = tv.channels
        if category == "★" {
            list = list.filter { tv.favourites.contains($0.id) }
        } else if !category.isEmpty {
            list = list.filter { $0.category == category }
        }
        let q = search.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty { list = list.filter { $0.name.localizedCaseInsensitiveContains(q) } }
        return list
    }

    private var channelList: some View {
        List {
            if let route = tv.routeMessage {
                Label(route, systemImage: tv.routeViaVpn ? "lock.shield" : "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(tv.routeViaVpn ? Color.secondary : Color.orange)
            }
            ForEach(filtered) { channel in
                Button { playing = channel } label: { row(channel) }
                    .swipeActions {
                        Button {
                            toggleFavourite(channel)
                        } label: {
                            Label("Favourite", systemImage: tv.favourites.contains(channel.id) ? "star.slash" : "star")
                        }
                        .tint(.yellow)
                    }
            }
        }
        .listStyle(.plain)
        .searchable(text: $search, prompt: "Search channels")
        .overlay {
            if filtered.isEmpty {
                placeholder(category == "★" ? "No favourites yet" : "Nothing here",
                            category == "★" ? "Swipe left on a channel to add it." : "Try another category or search.")
            }
        }
    }

    private func row(_ channel: TvChannel) -> some View {
        HStack(spacing: 12) {
            AsyncImage(url: tv.iconURL(for: channel)) { image in
                image.resizable().scaledToFit()
            } placeholder: {
                Image(systemName: "tv").foregroundStyle(.secondary)
            }
            .frame(width: 48, height: 32)
            Text(channel.name)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer()
            if tv.favourites.contains(channel.id) {
                Image(systemName: "star.fill").foregroundStyle(.yellow).font(.caption)
            }
        }
    }

    private var categoryMenu: some View {
        Menu {
            Picker("Category", selection: $category) {
                Text("All channels").tag("")
                Label("Favourites", systemImage: "star").tag("★")
                ForEach(tv.categories) { Text($0.name).tag($0.id) }
            }
        } label: {
            Label(categoryName, systemImage: "line.3.horizontal.decrease.circle")
                .labelStyle(.titleAndIcon)
        }
    }

    private var categoryName: String {
        if category.isEmpty { return "All" }
        if category == "★" { return "Favourites" }
        return tv.categories.first { $0.id == category }?.name ?? "All"
    }

    private func toggleFavourite(_ channel: TvChannel) {
        if tv.favourites.contains(channel.id) { tv.favourites.remove(channel.id) } else { tv.favourites.insert(channel.id) }
    }

    private func placeholder(_ title: String, _ text: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "tv").font(.system(size: 44)).foregroundStyle(.secondary)
            Text(title).font(.title3.bold())
            Text(text).multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Full-screen player for one channel.
struct TVPlayerView: View {
    let channel: TvChannel
    @EnvironmentObject private var tv: TvClient
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = PlayerModel()

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            PlayerController(player: model.player).ignoresSafeArea()

            if let error = model.error {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                    Text("Couldn't play \(channel.name)").font(.headline)
                    Text(tv.lastStreamError ?? error).multilineTextAlignment(.center).font(.subheadline)
                    Button("Try again") { start() }.buttonStyle(.borderedProminent)
                }
                .foregroundStyle(.white)
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.waiting {
                ProgressView("Starting \(channel.name)…").tint(.white).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Button {
                model.stop()
                tv.stopChannel()
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 30))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.5))
            }
            .padding(16)
        }
        .onAppear { start() }
        .onDisappear { model.stop() }
    }

    private func start() {
        guard let url = tv.playURL(for: channel) else {
            model.error = "The phone's player relay didn't start. Close and reopen Remote Desk."
            return
        }
        model.play(url)
    }
}

final class PlayerModel: ObservableObject {
    let player = AVPlayer()
    @Published var error: String?
    @Published var waiting = true
    private var statusObserver: NSKeyValueObservation?
    private var timeObserver: NSKeyValueObservation?

    func play(_ url: URL) {
        error = nil
        waiting = true
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 4
        statusObserver = item.observe(\.status) { [weak self] item, _ in
            DispatchQueue.main.async {
                if item.status == .failed {
                    self?.waiting = false
                    self?.error = item.error?.localizedDescription ?? "Playback failed."
                }
            }
        }
        timeObserver = player.observe(\.timeControlStatus) { [weak self] p, _ in
            DispatchQueue.main.async {
                if p.timeControlStatus == .playing { self?.waiting = false }
            }
        }
        player.replaceCurrentItem(with: item)
        player.play()
    }

    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        statusObserver = nil
        timeObserver = nil
    }
}

private struct PlayerController: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.allowsPictureInPicturePlayback = false
        vc.videoGravity = .resizeAspect
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if vc.player !== player { vc.player = player }
    }
}
