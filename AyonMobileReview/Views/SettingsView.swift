import PhotosUI
import SwiftUI

/// The account, and how the app looks on this iPhone.
struct SettingsView: View {
    let connection: Connection

    @Environment(Session.self) private var session
    @Environment(Appearance.self) private var appearance
    @Environment(\.dismiss) private var dismiss
    @AppStorage(MobileData.savesKey) private var savesMobileData = false
    @AppStorage(VideoCache.sizeKey) private var cacheSize = VideoCache.defaultSize
    @State private var user: Artist?
    @State private var asksToLogOut = false
    @State private var choosesPhoto = false
    @State private var choosesFile = false
    @State private var photo: PhotosPickerItem?
    /// Why the image did not become the logo.
    @State private var failure: String?
    @State private var icon = AppIcon.current
    @State private var iconFailure: String?

    var body: some View {
        NavigationStack {
            Form {
                account
                mobileData
                videoCache
                logo
                if AppIcon.all.count > 1 { appIcon }
                accentColor
            }
            .listSectionSpacing(.compact)
            .contentMargins(.top, 0, for: .scrollContent)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") { dismiss() }.tint(.primary)
                }
            }
        }
        .task { user = try? await connection.client.user() }
        .photosPicker(isPresented: $choosesPhoto, selection: $photo, matching: .images, preferredItemEncoding: .current)
        .onChange(of: photo) {
            guard let item = photo else { return }
            photo = nil
            setLogo { try await item.loadTransferable(type: Data.self) }
        }
        .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.image]) { result in
            setLogo {
                let url = try result.get()
                let isScoped = url.startAccessingSecurityScopedResource()
                defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
                return try Data(contentsOf: url)
            }
        }
        .alert("Could Not Use the Image", isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } }) {
        } message: {
            Text(failure ?? "")
        }
        .alert("Could Not Change the App Icon", isPresented: Binding { iconFailure != nil } set: { if !$0 { iconFailure = nil } }) {
        } message: {
            Text(iconFailure ?? "")
        }
    }

    private var server: String {
        let url = connection.client.baseURL
        return (url.host() ?? "") + (url.port.map { ":\($0)" } ?? "")
    }

    private func setLogo(_ load: @escaping () async throws -> Data?) {
        Task {
            do {
                if let data = try await load() { try await appearance.setLogo(data) }
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func setIcon(_ choice: AppIcon) {
        guard choice != icon else { return }
        Task {
            do {
                try await UIApplication.shared.setAlternateIconName(choice.name)
            } catch {
                iconFailure = error.localizedDescription
            }
            icon = AppIcon.current
        }
    }

    // MARK: Parts

    private var account: some View {
        Section("Account") {
            HStack(spacing: 12) {
                if let user {
                    Avatar(user: user.name, fullName: user.fullName, size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(user.title).font(.headline)
                        if user.title != user.name { Text(user.name).font(.subheadline).foregroundStyle(.secondary) }
                    }
                } else {
                    Circle().fill(.quaternary).frame(width: 44, height: 44)
                }
            }
            .frame(minHeight: 44)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            .accessibilityElement(children: .combine)
            LabeledContent("Server", value: server)
            Button("Log Out", role: .destructive) { asksToLogOut = true }
                .confirmationDialog("Log out of AYON?", isPresented: $asksToLogOut, titleVisibility: .visible) {
                    Button("Log Out", role: .destructive) { session.logOut() }
                } message: {
                    Text("This also empties the playlist.")
                }
        }
    }

    private var mobileData: some View {
        Section {
            Toggle("Low Data", isOn: $savesMobileData)
        } footer: {
            Text("On mobile data, videos in the feed wait until you tap play.")
        }
    }

    private var videoCache: some View {
        Section {
            VStack(spacing: 4) {
                LabeledContent("Cache Size", value: sizeText(cacheSize)).monospacedDigit()
                Slider(value: $cacheSize, in: VideoCache.sizes, step: 50) {
                    Text("Cache Size")
                } minimumValueLabel: {
                    Text(sizeText(VideoCache.sizes.lowerBound)).font(.caption).foregroundStyle(.secondary)
                } maximumValueLabel: {
                    Text(sizeText(VideoCache.sizes.upperBound)).font(.caption).foregroundStyle(.secondary)
                } onEditingChanged: { isEditing in
                    if !isEditing { connection.videos.updateSize() }
                }
            }
        } footer: {
            Text("Room on this iPhone for videos that are downloaded in advance.")
        }
    }

    private func sizeText(_ megabytes: Double) -> String {
        megabytes < 1000 ? "\(Int(megabytes)) MB" : "1 GB"
    }

    private var logo: some View {
        Section {
            HStack(spacing: 10) {
                ForEach(appearance.logos, id: \.self) { choice in
                    option(choice.title, isSelected: choice == appearance.logo) { appearance.choose(choice) } picture: {
                        if let image = appearance.image(choice) {
                            Image(uiImage: image).resizable().scaledToFit()
                                .padding(10)
                                .frame(maxWidth: .infinity).frame(height: 56)
                                .background(.black, in: .rect(cornerRadius: 13))
                        }
                    }
                }
            }
            .padding(.vertical, 2)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            Menu {
                Button("Photos", systemImage: "photo.on.rectangle") { choosesPhoto = true }
                Button("Files", systemImage: "folder") { choosesFile = true }
            } label: {
                Text("Choose Image…").frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }
            if appearance.logos.contains(.picked) {
                Button("Remove Picked Image", role: .destructive) { withAnimation { appearance.removePickedLogo() } }
            }
        } header: {
            Text("Logo")
        } footer: {
            Text("Shown on the login page and at the bottom of the side menu. A PNG with a transparent background looks best.")
        }
    }

    private var appIcon: some View {
        Section("App Icon") {
            HStack(spacing: 14) {
                ForEach(AppIcon.all) { choice in
                    option(choice.title, isSelected: choice == icon) { setIcon(choice) } picture: {
                        Image(choice.preview).resizable()
                            .frame(width: 56, height: 56)
                            .clipShape(.rect(cornerRadius: 13))
                            .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.15), lineWidth: 0.5) }
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    /// A picture to choose, with its name below and a frame when it is the chosen one.
    private func option(
        _ title: String, isSelected: Bool, action: @escaping () -> Void, @ViewBuilder picture: () -> some View
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                picture()
                    .padding(4)
                    .overlay { if isSelected { RoundedRectangle(cornerRadius: 17).strokeBorder(.tint, lineWidth: 2) } }
                Text(title).font(.caption2).foregroundStyle(isSelected ? .primary : .secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var accentColor: some View {
        Section {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 12) {
                ForEach(Appearance.choices, id: \.self) { choice in
                    Button { appearance.setAccent(choice) } label: {
                        swatch(Color(uiColor: Appearance.uiColor(choice)), isSelected: appearance.accent == choice)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Appearance.uiColor(choice).accessibilityName)
                    .accessibilityAddTraits(appearance.accent == choice ? .isSelected : [])
                }
                ColorPicker(
                    "Other Color",
                    selection: Binding { appearance.accentColor } set: { appearance.setAccent(Appearance.hex($0)) },
                    supportsOpacity: false
                )
                .labelsHidden()
                .scaleEffect(1.25)
                .frame(width: 44, height: 44)
            }
            .padding(.vertical, 2)
        } header: {
            Text("Accent Color")
        } footer: {
            Text(Bundle.main.appVersion).font(.caption2).frame(maxWidth: .infinity).padding(.top, 6)
        }
    }

    private func swatch(_ color: Color, isSelected: Bool) -> some View {
        Circle().fill(color)
            .frame(width: 36, height: 36)
            .overlay { if isSelected { Image(systemName: "checkmark").font(.footnote.bold()).foregroundStyle(.black) } }
            .padding(4)
            .overlay { if isSelected { Circle().strokeBorder(.white, lineWidth: 2) } }
            .contentShape(.circle)
    }
}
