import SwiftUI
import AVKit
import Combine

// MARK: - App Entry Point
@main
struct IPTVApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

// MARK: - AppDelegate for Orientation & Audio
class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientationLock: UIInterfaceOrientationMask = .portrait

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey : Any]? = nil) -> Bool {
        // Ensure audio plays even if the iPhone's silent switch is turned on
        // Run asynchronously off the main thread to prevent UI unresponsiveness warnings
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
                try AVAudioSession.sharedInstance().setActive(true)
            } catch {
                print("Failed to set audio session category: \(error)")
            }
        }
        return true
    }

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        return AppDelegate.orientationLock
    }
}

// MARK: - Language Configuration
enum IPTVLanguage: String, CaseIterable {
    case telugu = "Telugu"
    case us = "US"
    case uk = "UK"
    case hindi = "Hindi"

    var urlString: String {
        switch self {
        case .telugu: return "https://iptv-org.github.io/iptv/languages/tel.m3u"
        case .us:     return "https://iptv-org.github.io/iptv/countries/us.m3u"
        case .uk:     return "https://iptv-org.github.io/iptv/countries/uk.m3u"
        case .hindi:  return "https://iptv-org.github.io/iptv/languages/hin.m3u"
        }
    }
}

// MARK: - Data Models
struct Channel: Identifiable, Hashable {
    var id: String { name + streamURL.absoluteString }
    let name: String

    var cleanName: String {
        var s = name.components(separatedBy: .newlines).joined(separator: " ")
        if let i = s.firstIndex(of: "(") { s = String(s[..<i]) }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var shortName: String {
        let c = cleanName
        return c.count > 14 ? String(c.prefix(14)) + "..." : c
    }

    let streamURL: URL
    let logoURL: URL?
    let category: String
}

// MARK: - Playlist Manager
class PlaylistManager: ObservableObject {
    @Published var channels: [Channel] = []
    @Published var isLoading = false

    @Published var favoriteChannelNames: Set<String> = [] {
        didSet { saveFavorites() }
    }

    private var playlistCache: [IPTVLanguage: [Channel]] = [:]

    init() { loadFavorites() }

    var favoriteChannels: [Channel] {
        channels.filter { favoriteChannelNames.contains($0.name) }
    }

    func toggleFavorite(channel: Channel) {
        if favoriteChannelNames.contains(channel.name) {
            favoriteChannelNames.remove(channel.name)
        } else {
            favoriteChannelNames.insert(channel.name)
        }
    }

    private func saveFavorites() {
        if let data = try? JSONEncoder().encode(Array(favoriteChannelNames)) {
            UserDefaults.standard.set(data, forKey: "iOS_iptv_favorites")
        }
    }

    private func loadFavorites() {
        if let data = UserDefaults.standard.data(forKey: "iOS_iptv_favorites"),
           let saved = try? JSONDecoder().decode([String].self, from: data) {
            favoriteChannelNames = Set(saved)
        }
    }

    @MainActor
    func loadPlaylist(for language: IPTVLanguage) async {
        if let cached = playlistCache[language] {
            self.channels = cached
            return
        }
        self.channels = []
        self.isLoading = true
        guard let url = URL(string: language.urlString) else { self.isLoading = false; return }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            if let content = String(data: data, encoding: .utf8) {
                let parsed = parseM3U(content: content)
                self.channels = parsed
                self.playlistCache[language] = parsed
            }
            isLoading = false
        } catch {
            print("Load error: \(error)")
            isLoading = false
        }
    }

    private func parseM3U(content: String) -> [Channel] {
        var result: [Channel] = []
        let lines = content.components(separatedBy: .newlines)
        var name = "Unknown Channel"
        var logo: URL? = nil
        var category = "Uncategorized"

        for line in lines {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("#EXTINF:") {
                if let r = t.range(of: "tvg-logo=\""), let e = t[r.upperBound...].firstIndex(of: "\"") {
                    logo = URL(string: String(t[r.upperBound..<e]))
                }
                if let r = t.range(of: "group-title=\""), let e = t[r.upperBound...].firstIndex(of: "\"") {
                    category = String(t[r.upperBound..<e])
                }
                if let ci = t.lastIndex(of: ",") {
                    let n = String(t[t.index(after: ci)...]).trimmingCharacters(in: .whitespaces)
                    if !n.isEmpty { name = n }
                }
            } else if t.hasPrefix("http"), let url = URL(string: t) {
                result.append(Channel(name: name, streamURL: url, logoURL: logo, category: category))
                name = "Unknown Channel"; logo = nil; category = "Uncategorized"
            }
        }
        return result
    }
}

// MARK: - App Root
struct ContentView: View {
    @StateObject private var manager = PlaylistManager()
    @State private var selectedLanguage: IPTVLanguage = .telugu // Defaulting to Telugu

    var body: some View {
        TabView {
            HomeView(manager: manager, selectedLanguage: $selectedLanguage)
                .tabItem { Label("Live TV", systemImage: "play.tv.fill") }

            FavoritesView(manager: manager)
                .tabItem { Label("Favorites", systemImage: "heart.fill") }

            SearchView(manager: manager)
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
        }
        .task(id: selectedLanguage) {
            await manager.loadPlaylist(for: selectedLanguage)
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Home View
struct HomeView: View {
    @ObservedObject var manager: PlaylistManager
    @Binding var selectedLanguage: IPTVLanguage

    @State private var selectedCategory: String = "All"
    @State private var playingChannel: Channel?

    let categories = ["All", "Sports", "Entertainment", "News", "Kids"]

    let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var filteredChannels: [Channel] {
        if selectedCategory == "All" { return manager.channels }
        return manager.channels.filter {
            $0.category.localizedCaseInsensitiveContains(selectedCategory)
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if manager.isLoading {
                    VStack(spacing: 16) {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(.white)
                            .scaleEffect(1.4)
                        Text("Loading \(selectedLanguage.rawValue) channels...")
                            .foregroundColor(.gray)
                            .font(.subheadline)
                    }
                } else if manager.channels.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "tv.slash")
                            .font(.system(size: 50))
                            .foregroundColor(.gray)
                        Text("No channels found")
                            .foregroundColor(.gray)
                    }
                } else {
                    ScrollView {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(categories, id: \.self) { cat in
                                    CategoryChip(
                                        title: cat,
                                        isSelected: selectedCategory == cat
                                    ) {
                                        selectedCategory = cat
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                        }

                        // Horizontal favorites row has been completely removed from here

                        Text(selectedCategory == "All" ? "All Channels" : selectedCategory)
                            .font(.headline)
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.top, 4)

                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(filteredChannels) { channel in
                                let isFav = manager.favoriteChannelNames.contains(channel.name)
                                ChannelCard(
                                    channel: channel,
                                    isFavorite: isFav
                                ) {
                                    playingChannel = channel
                                } toggleFavorite: {
                                    manager.toggleFavorite(channel: channel)
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 20)
                    }
                }
            }
            .navigationTitle(selectedLanguage.rawValue)
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        ForEach(IPTVLanguage.allCases, id: \.self) { lang in
                            Button {
                                selectedLanguage = lang
                            } label: {
                                HStack {
                                    Text(lang.rawValue)
                                    if lang == selectedLanguage {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(selectedLanguage.rawValue)
                                .font(.subheadline)
                            Image(systemName: "chevron.down")
                                .font(.caption)
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.15))
                        .clipShape(Capsule())
                    }
                }
            }
        }
        .fullScreenCover(item: $playingChannel) { channel in
            VideoPlayerView(channel: channel)
        }
    }
}

// MARK: - Favorites View
struct FavoritesView: View {
    @ObservedObject var manager: PlaylistManager
    @State private var playingChannel: Channel?

    let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if manager.favoriteChannels.isEmpty {
                    VStack(spacing: 16) {
                        Image(systemName: "heart.slash")
                            .font(.system(size: 50))
                            .foregroundColor(.gray)
                        Text("No favorites yet")
                            .font(.headline)
                            .foregroundColor(.white)
                        Text("Long-press any channel to add it to favorites")
                            .font(.subheadline)
                            .foregroundColor(.gray)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 40)
                    }
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(manager.favoriteChannels) { channel in
                                ChannelCard(
                                    channel: channel,
                                    isFavorite: true
                                ) {
                                    playingChannel = channel
                                } toggleFavorite: {
                                    manager.toggleFavorite(channel: channel)
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                        .padding(.bottom, 20)
                    }
                }
            }
            .navigationTitle("Favorites")
            .navigationBarTitleDisplayMode(.large)
        }
        .fullScreenCover(item: $playingChannel) { channel in
            VideoPlayerView(channel: channel)
        }
    }
}

// MARK: - Search View
struct SearchView: View {
    @ObservedObject var manager: PlaylistManager
    @State private var searchText = ""
    @State private var playingChannel: Channel?

    let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var filteredChannels: [Channel] {
        if searchText.isEmpty { return [] }
        return manager.channels.filter {
            $0.cleanName.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if searchText.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 48))
                            .foregroundColor(.gray.opacity(0.5))
                        Text("Search for channels")
                            .foregroundColor(.gray)
                            .font(.subheadline)
                    }
                } else if filteredChannels.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "tv.slash")
                            .font(.system(size: 48))
                            .foregroundColor(.gray.opacity(0.5))
                        Text("No results for \"\(searchText)\"")
                            .foregroundColor(.gray)
                            .font(.subheadline)
                    }
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(filteredChannels) { channel in
                                let isFav = manager.favoriteChannelNames.contains(channel.name)
                                ChannelCard(
                                    channel: channel,
                                    isFavorite: isFav
                                ) {
                                    playingChannel = channel
                                } toggleFavorite: {
                                    manager.toggleFavorite(channel: channel)
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                        .padding(.bottom, 20)
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search channels...")
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.large)
        }
        .fullScreenCover(item: $playingChannel) { channel in
            VideoPlayerView(channel: channel)
        }
    }
}

// MARK: - Channel Card
struct ChannelCard: View {
    let channel: Channel
    let isFavorite: Bool
    let onTap: () -> Void
    let toggleFavorite: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 0) {

                ZStack {
                    Rectangle()
                        .fill(Color.white.opacity(0.06))

                    if let logoURL = channel.logoURL {
                        AsyncImage(url: logoURL) { image in
                            image.resizable()
                                .aspectRatio(contentMode: .fit)
                                .padding(14)
                        } placeholder: {
                            Image(systemName: "play.tv.fill")
                                .font(.system(size: 28))
                                .foregroundColor(.white.opacity(0.25))
                        }
                    } else {
                        Image(systemName: "play.tv.fill")
                            .font(.system(size: 28))
                            .foregroundColor(.white.opacity(0.25))
                    }

                    if isFavorite {
                        VStack {
                            HStack {
                                Spacer()
                                Image(systemName: "heart.fill")
                                    .font(.caption)
                                    .foregroundColor(.red)
                                    .padding(8)
                            }
                            Spacer()
                        }
                    }
                }
                .aspectRatio(16/9, contentMode: .fit)
                .clipped()

                VStack(alignment: .leading, spacing: 3) {
                    Text(channel.shortName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)

                    Text(channel.category)
                        .font(.system(size: 11))
                        .foregroundColor(.gray)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .background(Color.white.opacity(0.07))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                toggleFavorite()
            } label: {
                Label(
                    isFavorite ? "Remove from Favorites" : "Add to Favorites",
                    systemImage: isFavorite ? "heart.slash" : "heart"
                )
            }

            Button {
                UIPasteboard.general.string = channel.streamURL.absoluteString
            } label: {
                Label("Copy Stream URL", systemImage: "link")
            }
        }
    }
}

// MARK: - Category Chip
struct CategoryChip: View {
    let title: String
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            Text(title)
                .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                .foregroundColor(isSelected ? .black : .white.opacity(0.7))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(isSelected ? Color.white : Color.white.opacity(0.12))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Custom Video Player (No Default Controls)
struct CustomVideoPlayer: UIViewRepresentable {
    let player: AVPlayer
    
    func makeUIView(context: Context) -> VideoPlayerUIView {
        let view = VideoPlayerUIView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        return view
    }
    
    func updateUIView(_ uiView: VideoPlayerUIView, context: Context) {
        uiView.playerLayer.player = player
    }
}

class VideoPlayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

// MARK: - AirPlay Button
struct AirPlayView: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = .white
        picker.activeTintColor = .systemBlue
        picker.backgroundColor = .clear
        return picker
    }
    
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

// MARK: - Video Player View
struct VideoPlayerView: View {
    let channel: Channel
    @State private var player: AVPlayer?
    @State private var isControlsVisible = true
    @State private var currentTime = ""
    @Environment(\.dismiss) var dismiss

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let player = player {
                CustomVideoPlayer(player: player)
                    .ignoresSafeArea()
            }

            if isControlsVisible {
                VStack {
                    HStack {
                        Button {
                            closePlayer()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "chevron.left") // Updated to back arrow
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundColor(.white)
                            }
                            .frame(width: 48, height: 48)
                            .background(Color.black.opacity(0.6))
                            .clipShape(Circle())
                        }

                        Spacer()

                        HStack(spacing: 10) {
                            if let logoURL = channel.logoURL {
                                AsyncImage(url: logoURL) { image in
                                    image.resizable()
                                        .aspectRatio(contentMode: .fit)
                                        .frame(width: 36, height: 36)
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                } placeholder: {
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(Color.white.opacity(0.1))
                                        .frame(width: 36, height: 36)
                                }
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(channel.cleanName)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                Text(channel.category)
                                    .font(.system(size: 11))
                                    .foregroundColor(.white.opacity(0.6))
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.5))
                        .clipShape(RoundedRectangle(cornerRadius: 10))

                        Spacer()

                        HStack(spacing: 12) {
                            AirPlayView()
                                .frame(width: 48, height: 48)
                                .background(Color.black.opacity(0.6))
                                .clipShape(Circle())
                            
                            Text(currentTime)
                                .font(.system(size: 15, weight: .medium, design: .monospaced))
                                .foregroundColor(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .frame(height: 48)
                                .background(Color.black.opacity(0.6))
                                .clipShape(Capsule())
                        }
                    }
                    .padding(.horizontal, 30)
                    .padding(.top, 24) // Reduced padding so it's closer to the top edge

                    Spacer()
                }
                .background(
                    LinearGradient(
                        colors: [.black.opacity(0.7), .clear, .clear],
                        startPoint: .top,
                        endPoint: .center
                    )
                    .ignoresSafeArea()
                )
                .transition(.opacity)
            }
        }
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.2)) {
                isControlsVisible.toggle()
            }
            if isControlsVisible {
                scheduleAutoHide()
            }
        }
        .onAppear {
            let p = AVPlayer(url: channel.streamURL)
            self.player = p
            p.play()
            updateClock()
            scheduleAutoHide()
        }
        .onDisappear {
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            player = nil
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            updateClock()
        }
        .statusBarHidden(true)
        .supportedInterfaceOrientations(.landscape)
    }

    private func closePlayer() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        
        AppDelegate.orientationLock = .portrait
        if #available(iOS 16.0, *) {
            let windowScene = UIApplication.shared.connectedScenes
                .first as? UIWindowScene
            windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
        }
        dismiss()
    }

    private func scheduleAutoHide() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { // Updated to 5 seconds
            withAnimation(.easeInOut(duration: 0.3)) {
                isControlsVisible = false
            }
        }
    }

    private func updateClock() {
        let f = DateFormatter()
        f.timeStyle = .short
        currentTime = f.string(from: Date())
    }
}

// MARK: - Landscape Orientation Lock
extension View {
    func supportedInterfaceOrientations(_ orientations: UIInterfaceOrientationMask) -> some View {
        self.onAppear {
            AppDelegate.orientationLock = orientations
        }
        .onDisappear {
            AppDelegate.orientationLock = .portrait
        }
    }
}
