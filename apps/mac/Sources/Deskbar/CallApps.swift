import AppKit
import AVFoundation
import DeskbarCore
import Speech

/// Zoom, through the Meeting menu it shows during a call. The titles there say what is on now,
/// so state is read rather than guessed. English menus only.
final class ZoomControl: CallControl {
    static let bundle = "us.zoom.xos"
    static let titles: [CallButton: [String]] = [
        .mute: ["mute audio", "unmute audio"], .camera: ["stop video", "start video"], .leave: ["leave meeting", "leave"],
    ]
    private func copy<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value as? T : nil
    }
    private func meetingItems() -> [(title: String, item: AXUIElement)] {
        guard AXIsProcessTrusted(), let app = NSRunningApplication.runningApplications(withBundleIdentifier: ZoomControl.bundle).first else { return [] }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.5)
        guard let bar: AXUIElement = copy(element, kAXMenuBarAttribute), let menus: [AXUIElement] = copy(bar, kAXChildrenAttribute),
              let meeting = menus.first(where: { (copy($0, kAXTitleAttribute) as String?)?.lowercased() == "meeting" }),
              let menu = (copy(meeting, kAXChildrenAttribute) as [AXUIElement]?)?.first, let items: [AXUIElement] = copy(menu, kAXChildrenAttribute) else { return [] }
        return items.compactMap { item in
            guard let title: String = copy(item, kAXTitleAttribute), copy(item, kAXEnabledAttribute) as Bool? != false else { return nil }
            return (title.lowercased(), item)
        }
    }
    private func item(_ button: CallButton, _ items: [(title: String, item: AXUIElement)]) -> (title: String, item: AXUIElement)? {
        items.first { ZoomControl.titles[button]!.contains($0.title) }
    }
    func state() -> CallState? {
        let items = meetingItems()
        guard let mute = item(.mute, items) else { return nil }
        return CallState(app: "Zoom", muted: mute.title.hasPrefix("unmute"), cameraOff: item(.camera, items).map { $0.title.hasPrefix("start") },
                         canLeave: item(.leave, items) != nil)
    }
    func press(_ button: CallButton) -> Bool {
        guard let found = item(button, meetingItems()) else { return false }
        return AXUIElementPerformAction(found.item, kAXPressAction as CFString) == .success
    }
}

/// Words this Mac's microphone hears, recognised on the Mac. Audio is never stored or sent.
final class SpeechNotes: NoteSource {
    private let queue = DispatchQueue(label: "deskbar.speech")
    private var engine: AVAudioEngine?, request: SFSpeechAudioBufferRecognitionRequest?, task: SFSpeechRecognitionTask?
    private var earlier: [String] = [], run = 0

    func start(lines: @escaping ([String]) -> Void, failed: @escaping (String) -> Void) {
        queue.async { self.run += 1; self.earlier = []; let run = self.run
            SFSpeechRecognizer.requestAuthorization { status in
                guard status == .authorized else { return failed("Allow Speech Recognition in System Settings") }
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    guard granted else { return failed("Allow the microphone in System Settings") }
                    self.queue.async { if self.run == run { self.listen(run, lines, failed) } }
                }
            }
        }
    }
    private func listen(_ run: Int, _ lines: @escaping ([String]) -> Void, _ failed: @escaping (String) -> Void) {
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            return failed("Speech is not available on this Mac")
        }
        let engine = AVAudioEngine(), request = SFSpeechAudioBufferRecognitionRequest(), input = engine.inputNode, format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return failed("No microphone found") }
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in request.append(buffer) }
        do { try engine.start() } catch { return failed("The microphone could not start") }
        (self.engine, self.request) = (engine, request)
        let began = Date()
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            self?.queue.async {
                guard let self, self.run == run else { return }
                let now = result.map { CallProvider.lines($0.bestTranscription.segments.map { ($0.substring, $0.timestamp, $0.duration) }) } ?? []
                if !now.isEmpty { lines(self.earlier + now) }
                guard error != nil || result?.isFinal == true else { return }
                // Recognition ends by itself after a while. Carry on, unless it fails at once.
                self.earlier = Array((self.earlier + now).suffix(20))
                self.close()
                if error != nil, Date().timeIntervalSince(began) < 2 { failed("Speech recognition stopped") } else { self.listen(run, lines, failed) }
            }
        }
    }
    private func close() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        request?.endAudio()
        task?.cancel()
        (engine, request, task) = (nil, nil, nil)
    }
    func stop() { queue.async { self.run += 1; self.earlier = []; self.close() } }
}
