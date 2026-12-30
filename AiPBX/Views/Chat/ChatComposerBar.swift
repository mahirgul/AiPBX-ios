import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit
import AVFoundation

internal struct LoadedChatAttachment {
    let data: Data
    let fileName: String
    let mimeType: String
}

internal enum ChatAttachmentLoader {
    static let maxUploadBytes = 25 * 1024 * 1024
    /// Fits within both Meta Graph API's 5 MB image cap and AiPBX's 25 MB upload limit.
    static let maxImageUploadBytes = 4_800_000
    static let maxImagePixelDimension: CGFloat = 1920

    /// Renders any `UIImage` (including `.heic`/`.heif` or rotated camera captures) upright in sRGB,
    /// caps its longest pixel edge at 1920 px, and encodes standard JPEG (`.jpg`, `image/jpeg`).
    static func normalizeImageForUpload(_ image: UIImage, timestamp: Int = Int(Date().timeIntervalSince1970)) -> LoadedChatAttachment? {
        let pixelW = max(1, image.size.width * image.scale)
        let pixelH = max(1, image.size.height * image.scale)
        let longest = max(pixelW, pixelH)
        let ratio = longest > maxImagePixelDimension ? (maxImagePixelDimension / longest) : 1.0
        let targetSize = CGSize(width: max(1, floor(pixelW * ratio)), height: max(1, floor(pixelH * ratio)))

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1.0
        format.opaque = true
        let rendered = UIGraphicsImageRenderer(size: targetSize, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: targetSize))
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }

        var jpeg = rendered.jpegData(compressionQuality: 0.82)
        if let current = jpeg, current.count > maxImageUploadBytes {
            jpeg = rendered.jpegData(compressionQuality: 0.62)
        }
        guard let finalData = jpeg, !finalData.isEmpty, finalData.count <= maxImageUploadBytes else {
            return nil
        }
        return LoadedChatAttachment(
            data: finalData,
            fileName: "photo_\(timestamp).jpg",
            mimeType: "image/jpeg"
        )
    }

    static func loadPhoto(_ item: PhotosPickerItem) async -> LoadedChatAttachment? {
        guard let data = try? await item.loadTransferable(type: Data.self),
              !data.isEmpty,
              data.count <= maxUploadBytes else {
            return nil
        }
        let ts = Int(Date().timeIntervalSince1970)
        let contentType = item.supportedContentTypes.first

        // Preserve animated GIFs and web-safe PNG/WebP images when already within the 4.8 MB image cap.
        if let ct = contentType {
            if ct.conforms(to: .gif), data.count <= maxImageUploadBytes {
                return LoadedChatAttachment(data: data, fileName: "photo_\(ts).gif", mimeType: "image/gif")
            }
            if ct.conforms(to: .png), data.count <= maxImageUploadBytes {
                return LoadedChatAttachment(data: data, fileName: "photo_\(ts).png", mimeType: "image/png")
            }
            if ct.conforms(to: .webP), data.count <= maxImageUploadBytes {
                return LoadedChatAttachment(data: data, fileName: "photo_\(ts).webp", mimeType: "image/webp")
            }
        }

        // Transcode iPhone HEIC/HEIF, TIFF, BMP, and large camera-roll JPEGs/PNGs to upright JPEG.
        let normalized: LoadedChatAttachment? = await Task.detached(priority: .userInitiated) {
            guard let uiImage = UIImage(data: data) else { return nil }
            return normalizeImageForUpload(uiImage, timestamp: ts)
        }.value
        return normalized
    }

    static func loadSecurityScopedFile(_ url: URL) async -> LoadedChatAttachment? {
        let fileName = url.lastPathComponent
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let maxBytes = maxUploadBytes
        let loadedData: Data? = await Task.detached(priority: .userInitiated) {
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }
            if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
               let size = values.fileSize, size > maxBytes {
                return nil
            }
            guard let data = try? Data(contentsOf: url), data.count <= maxBytes else {
                return nil
            }
            return data
        }.value
        guard let data = loadedData else { return nil }
        return LoadedChatAttachment(data: data, fileName: fileName, mimeType: mime)
    }
}

/// Native iOS camera photo picker (`UIImagePickerController`) wrapped for SwiftUI chat views.
internal struct CameraCapturePicker: UIViewControllerRepresentable {
    let onImageCaptured: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier]
        picker.cameraCaptureMode = .photo
        picker.allowsEditing = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        private let parent: CameraCapturePicker

        init(parent: CameraCapturePicker) {
            self.parent = parent
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            let image = (info[.editedImage] ?? info[.originalImage]) as? UIImage
            parent.dismiss()
            if let image {
                parent.onImageCaptured(image)
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

/// Shared AAC `.m4a` (`audio/mp4`) live voice-note recorder used by both internal and external chats.
@MainActor
internal final class VoiceNoteRecorder: NSObject, ObservableObject, AVAudioRecorderDelegate {
    @Published private(set) var isRecording: Bool = false
    @Published private(set) var elapsedSeconds: Int = 0

    private var recorder: AVAudioRecorder? = nil
    private var recordingUrl: URL? = nil
    private var timer: Timer? = nil
    private var interruptionObserver: NSObjectProtocol? = nil

    override init() {
        super.init()
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                if self?.isRecording == true {
                    self?.cancel()
                }
            }
        }
    }

    deinit {
        if let obs = interruptionObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    func requestAndStart(
        beforeStart: @escaping () -> Void,
        onPermissionDenied: @escaping () -> Void,
        onError: @escaping (String) -> Void
    ) {
        AudioSessionManager.shared.requestMicrophonePermission { [weak self] granted in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if granted {
                    beforeStart()
                    self.start(onError: onError)
                } else {
                    onPermissionDenied()
                }
            }
        }
    }

    func start(onError: (String) -> Void) {
        guard !isRecording else { return }
        guard AudioSessionManager.shared.beginVoiceNoteRecording() else {
            onError(L("Could not record audio."))
            return
        }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aipbx-voice-notes", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("voice_\(Int(Date().timeIntervalSince1970 * 1000)).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44100.0,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]
        do {
            let rec = try AVAudioRecorder(url: url, settings: settings)
            rec.delegate = self
            guard rec.prepareToRecord(), rec.record() else {
                AudioSessionManager.shared.endVoiceNoteRecording()
                try? FileManager.default.removeItem(at: url)
                AppLogManager.shared.error("VoiceNote", "AVAudioRecorder.record() returned false")
                onError(L("Could not record audio."))
                return
            }
            recorder = rec
            recordingUrl = url
            elapsedSeconds = 0
            isRecording = true
            timer?.invalidate()
            let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.elapsedSeconds += 1
                }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
            AppLogManager.shared.info("VoiceNote", "Started voice note recording")
        } catch {
            AudioSessionManager.shared.endVoiceNoteRecording()
            try? FileManager.default.removeItem(at: url)
            AppLogManager.shared.error("VoiceNote", "AVAudioRecorder init failed: \(error.localizedDescription)")
            onError(error.localizedDescription)
        }
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        recorder?.stop()
        recorder = nil
        if let url = recordingUrl {
            try? FileManager.default.removeItem(at: url)
        }
        recordingUrl = nil
        if isRecording {
            isRecording = false
            AudioSessionManager.shared.endVoiceNoteRecording()
            AppLogManager.shared.info("VoiceNote", "Canceled voice note recording")
        }
    }

    func finish() -> LoadedChatAttachment? {
        timer?.invalidate()
        timer = nil
        recorder?.stop()
        recorder = nil
        let recordedUrl = recordingUrl
        recordingUrl = nil
        let wasRecording = isRecording
        isRecording = false
        if wasRecording {
            AudioSessionManager.shared.endVoiceNoteRecording()
        }
        guard let url = recordedUrl else { return nil }
        defer { try? FileManager.default.removeItem(at: url) }
        guard let data = try? Data(contentsOf: url), data.count >= 256 else {
            AppLogManager.shared.warn("VoiceNote", "Recorded voice note was empty or too short")
            return nil
        }
        AppLogManager.shared.info("VoiceNote", "Finished voice note (\(data.count) bytes)")
        return LoadedChatAttachment(
            data: data,
            fileName: url.lastPathComponent,
            mimeType: "audio/mp4"
        )
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor in
            AppLogManager.shared.error("VoiceNote", "Encoder error: \(error?.localizedDescription ?? "unknown")")
            self.cancel()
        }
    }
}

/// Active voice recording bar replacing `ChatComposerBar` while recording a live voice note.
internal struct ChatVoiceRecordingBar: View {
    let elapsedSeconds: Int
    var accentColor: Color = AppTheme.brand
    let onCancel: () -> Void
    let onSend: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onCancel) {
                Image(systemName: "trash.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(AppTheme.dangerRed)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(AppTheme.dangerRedSoft))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("Cancel"))

            HStack(spacing: 8) {
                Circle()
                    .fill(AppTheme.dangerRed)
                    .frame(width: 9, height: 9)
                Text(ExternalChannelUi.formatRecordingDuration(elapsedSeconds))
                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                    .foregroundColor(.primary)
            }

            Spacer()

            Button(action: onSend) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(accentColor))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("Send"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(AppTheme.chromeSurface)
    }
}

/// Shared message composer bar used across internal (`ChatRoomView`) and external (`ExternalThreadView`) chats.
/// Keeps `photosPicker` and `fullScreenCover` camera presentation OUTSIDE `Menu` so UIKit menu dismissal
/// never tears down the picker presentation on iOS.
internal struct ChatComposerBar: View {
    @Binding var inputText: String
    @Binding var selectedPhotoItem: PhotosPickerItem?
    @Binding var showFileImporter: Bool

    var accentColor: Color = AppTheme.brand
    var accentSoftFill: Color? = nil
    var accentBorderOpacity: Double = 0.22
    var spacing: CGFloat = 10
    var showsAttachments: Bool = true
    var showsTemplateButton: Bool = false
    var showsVoiceButton: Bool = false
    var isBusy: Bool = false
    var showsSendSpinner: Bool = false
    var canSend: Bool

    var onInputChanged: ((String) -> Void)? = nil
    var onOpenTemplates: (() -> Void)? = nil
    var onStartVoiceRecording: (() -> Void)? = nil
    var onCameraCaptured: ((LoadedChatAttachment) -> Void)? = nil
    var onCameraPermissionDenied: (() -> Void)? = nil
    var onAttachmentError: ((String) -> Void)? = nil
    var onSend: () -> Void

    @State private var showPhotoLibraryPicker: Bool = false
    @State private var showCameraPicker: Bool = false

    private var resolvedSoftFill: Color {
        accentSoftFill ?? accentColor.opacity(0.12)
    }

    var body: some View {
        HStack(spacing: spacing) {
            if showsAttachments {
                Menu {
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button(action: requestCameraCapture) {
                            Label(L("Take photo"), systemImage: "camera")
                        }
                    }
                    Button(action: { showPhotoLibraryPicker = true }) {
                        Label(L("Choose from gallery"), systemImage: "photo.on.rectangle")
                    }
                    Button(action: { showFileImporter = true }) {
                        Label(L("Attach File"), systemImage: "doc")
                    }
                } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(accentColor)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(resolvedSoftFill))
                        .overlay(Circle().stroke(accentColor.opacity(accentBorderOpacity), lineWidth: 0.5))
                }
                .disabled(isBusy)
            }

            if showsTemplateButton, let onOpenTemplates {
                Button(action: onOpenTemplates) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(accentColor)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(resolvedSoftFill))
                        .overlay(Circle().stroke(accentColor.opacity(accentBorderOpacity), lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
            }

            TextField(L("Type a message..."), text: $inputText)
                .font(.system(size: 15))
                .textFieldStyle(PlainTextFieldStyle())
                .padding(.horizontal, 14)
                .frame(height: 38)
                .background(AppTheme.controlFill)
                .clipShape(Capsule())
                .onChange(of: inputText) { newVal in
                    onInputChanged?(newVal)
                }

            if showsVoiceButton, let onStartVoiceRecording {
                Button(action: onStartVoiceRecording) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(accentColor)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(resolvedSoftFill))
                        .overlay(Circle().stroke(accentColor.opacity(accentBorderOpacity), lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
                .accessibilityLabel(L("Audio"))
            }

            Button(action: onSend) {
                if showsSendSpinner {
                    ProgressView()
                        .frame(width: 34, height: 34)
                } else {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(canSend ? accentColor : Color.secondary.opacity(0.35)))
                }
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(AppTheme.chromeSurface)
        .photosPicker(
            isPresented: $showPhotoLibraryPicker,
            selection: $selectedPhotoItem,
            matching: .images
        )
        .fullScreenCover(isPresented: $showCameraPicker) {
            CameraCapturePicker { capturedImage in
                Task {
                    let prepared: LoadedChatAttachment? = await Task.detached(priority: .userInitiated) {
                        ChatAttachmentLoader.normalizeImageForUpload(capturedImage)
                    }.value
                    await MainActor.run {
                        if let prepared {
                            onCameraCaptured?(prepared)
                        } else {
                            onAttachmentError?(L("Could not read the file."))
                        }
                    }
                }
            }
            .ignoresSafeArea()
        }
    }

    private func requestCameraCapture() {
        AudioSessionManager.shared.requestCameraPermission { granted in
            if granted {
                showCameraPicker = true
            } else {
                onCameraPermissionDenied?()
            }
        }
    }
}
