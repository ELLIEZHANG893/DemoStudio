import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let demoStudioProject = UTType(exportedAs: "com.demostudio.project", conformingTo: .package)
}

@MainActor
final class HomeModel: ObservableObject {
    @Published var projects: [ProjectStore.Summary] = []
    @Published var screenGranted = ScreenPermission.isGranted

    func reload() {
        projects = ProjectStore.listProjects()
        screenGranted = ScreenPermission.isGranted
    }
}

@MainActor
final class HomeWindowController: NSWindowController {
    private let model = HomeModel()

    init(recorder: RecorderModel, onOpen: @escaping (URL) -> Void, onOpenPanel: @escaping () -> Void) {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 880, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.title = "Demo Studio"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(red: 0.075, green: 0.078, blue: 0.09, alpha: 1)
        window.minSize = CGSize(width: 680, height: 480)
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName("DemoStudioHome")
        super.init(window: window)
        window.contentView = NSHostingView(rootView: HomeView(
            model: model,
            recorder: recorder,
            onOpen: onOpen,
            onOpenPanel: onOpenPanel
        ))
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    required init?(coder: NSCoder) { nil }

    func reload() { model.reload() }
}

struct HomeView: View {
    @ObservedObject var model: HomeModel
    @ObservedObject var recorder: RecorderModel
    let onOpen: (URL) -> Void
    let onOpenPanel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    if !model.screenGranted { permissionBanner }
                    hero
                    library
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 28)
            }
        }
        .background(Theme.window)
        .foregroundStyle(.white)
        .ignoresSafeArea()
        .onAppear { model.reload() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Spacer().frame(width: 62)
            Image(systemName: "record.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(Theme.accent)
            Text("Demo Studio").font(.system(size: 14, weight: .semibold))
            Spacer()
            Button {
                onOpenPanel()
            } label: {
                Label("打开工程", systemImage: "folder")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.75))
            Button {
                NSWorkspace.shared.open(ProjectStore.libraryURL)
            } label: {
                Image(systemName: "arrow.up.forward.app")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.75))
            .help("在 Finder 中打开录制文件夹")
            .accessibilityLabel("在 Finder 中打开录制文件夹")
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
    }

    private var permissionBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.shield.fill").font(.system(size: 20)).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text("需要「屏幕与系统录音」权限").font(.system(size: 13, weight: .semibold))
                Text("在系统设置中勾选 Demo Studio 后，重新打开应用即可开始录制。")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.secondaryText)
            }
            Spacer()
            Button("前往授权") {
                _ = ScreenPermission.request()
                ScreenPermission.openSystemSettings()
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
        }
        .padding(14)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.orange.opacity(0.3)))
    }

    private var hero: some View {
        HStack(spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                Text("录一段漂亮的演示")
                    .font(.system(size: 24, weight: .bold))
                Text("点击处自动推近镜头、光标平滑放大、窗口悬浮在精致背景上。录完还能随时调整，再导出 MP4。")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Button {
                        recorder.showToolbar()
                    } label: {
                        HStack(spacing: 8) {
                            Circle().fill(.red).frame(width: 10, height: 10)
                            Text("新录制").font(.system(size: 14, weight: .semibold))
                        }
                        .padding(.horizontal, 18)
                        .frame(height: 38)
                        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Text("⌘⇧2 随时开始或停止")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.4))
                }
                .padding(.top, 6)
            }
            Spacer(minLength: 0)
            WallpaperSwatch(preset: WallpaperPreset.preset(id: "apricot"))
                .frame(width: 230, height: 130)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color(red: 0.12, green: 0.12, blue: 0.14))
                        .overlay(alignment: .topLeading) {
                            HStack(spacing: 4) {
                                Circle().fill(.red.opacity(0.8)).frame(width: 6, height: 6)
                                Circle().fill(.yellow.opacity(0.8)).frame(width: 6, height: 6)
                                Circle().fill(.green.opacity(0.8)).frame(width: 6, height: 6)
                            }
                            .padding(7)
                        }
                        .overlay {
                            Image(systemName: "cursorarrow")
                                .font(.system(size: 22, weight: .bold))
                                .offset(x: 30, y: 12)
                        }
                        .shadow(color: .black.opacity(0.35), radius: 10, y: 6)
                        .padding(18)
                )
                .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .padding(22)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.hairline))
    }

    private var library: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("最近的录制").font(.system(size: 15, weight: .semibold))
                Text("\(model.projects.count)").font(.system(size: 12)).foregroundStyle(.white.opacity(0.4))
                Spacer()
            }
            if model.projects.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "film.stack").font(.system(size: 28)).foregroundStyle(.white.opacity(0.3))
                    Text("还没有录制。点「新录制」开始第一段吧。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 50)
                .background(Theme.panel.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 300), spacing: 16)], spacing: 16) {
                    ForEach(model.projects) { project in
                        ProjectCard(project: project)
                            .onTapGesture { onOpen(project.url) }
                            .contextMenu {
                                Button("打开") { onOpen(project.url) }
                                Button("在 Finder 中显示") {
                                    NSWorkspace.shared.activateFileViewerSelecting([project.url])
                                }
                                Divider()
                                Button("移到废纸篓", role: .destructive) {
                                    NSWorkspace.shared.recycle([project.url]) { _, _ in
                                        Task { @MainActor in model.reload() }
                                    }
                                }
                            }
                    }
                }
            }
        }
    }
}

private struct ProjectCard: View {
    let project: ProjectStore.Summary
    @State private var hovering = false
    @State private var image: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottomTrailing) {
                thumbnail
                    .frame(height: 132)
                    .frame(maxWidth: .infinity)
                    .clipped()
                Text(formatTime(project.duration))
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 4))
                    .padding(8)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(project.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(project.createdAt.formatted(date: .abbreviated, time: .shortened))
                    if project.hasCamera {
                        Image(systemName: "person.crop.square")
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.45))
            }
            .padding(10)
        }
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(hovering ? Theme.accent : Theme.hairline, lineWidth: hovering ? 2 : 1))
        .scaleEffect(hovering ? 1.015 : 1)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .onHover { hovering = $0 }
        .contentShape(Rectangle())
        .task(id: project.url) { await loadThumbnail() }
    }

    /// Older projects (or ones copied in by hand) may lack a thumbnail: make one from the video.
    private func loadThumbnail() async {
        let url = ProjectStore.thumbnailURL(for: project.url)
        if !FileManager.default.fileExists(atPath: url.path),
           let manifest = try? ProjectStore.load(project.url) {
            await ProjectStore.writeThumbnail(for: project.url, screenFile: manifest.screen.file)
        }
        image = NSImage(contentsOf: url)
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let image {
            ZStack {
                WallpaperSwatch(preset: WallpaperPreset.preset(id: WallpaperPreset.defaultID))
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .shadow(color: .black.opacity(0.3), radius: 6, y: 3)
                    .padding(14)
            }
        } else {
            ZStack {
                Theme.raised
                Image(systemName: "film").font(.system(size: 26)).foregroundStyle(.white.opacity(0.3))
            }
        }
    }
}
