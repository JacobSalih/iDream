import CoreImage
import AVFoundation
import AVFAudio
import Darwin
import CoreLocation
import SwiftUI
import UIKit

/// What a running Mac shares with this device: the Shared folder in Files, and the clipboard. The Mac mounts
/// the folder and follows the clipboard through a small helper (host/share.c, tools/henge-agent.m).
enum Sharing {
    static var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Shared", isDirectory: true)
    }

    static let setUpCommand = "curl -s http://10.0.2.4/.idream/install | sh"
    /// Less background work and drawing in macOS (host/share.c, lighten_script), and back.
    static let lightenCommand = "curl -s http://10.0.2.4/.idream/lighten | sh"
    static let unlightenCommand = "curl -s http://10.0.2.4/.idream/unlighten | sh"

    /// Before a Mac starts.
    static func prepare() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A Unix socket's path can't be long, so the short temporary folder.
        let socket = (NSTemporaryDirectory() as NSString).appendingPathComponent("s.sock")
        henge_vm_share(folder.path, socket, Bundle.main.path(forResource: "henge-agent", ofType: "gz"))
    }

    /// The helper asks the server for news at most 25 s apart.
    static var helperRunning: Bool {
        let seen = henge_share_agent_seen()
        return seen >= 0 && seen < 40
    }

    static var helperOutdated: Bool {
        helperRunning && henge_share_agent_legacy() != 0
    }

    /// What is copied on the Mac is copied here too. The other way needs the system's paste button: iOS
    /// asks for permission whenever an app reads the clipboard on its own.
    static func followMacClipboard() async {
        while !Task.isCancelled {
            if let text = henge_share_take_clipboard() {
                UIPasteboard.general.string = String(cString: text)
                free(text)
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    /// Text from this device, pasted at the Mac's cursor. Without the helper it is typed, as far as the keyboard can.
    static func paste(_ text: String) {
        Task { @MainActor in
            if helperRunning {
                henge_share_set_clipboard(text)
                try? await Task.sleep(nanoseconds: 180_000_000) // for the helper to put it on the Mac's clipboard
                Keys.chord(Keys.command, "v")
            } else {
                await Keys.typeSlowly(text)
            }
        }
    }

    /// Types the set up command at the Mac's cursor, and stops there: the person using the Mac presses Return.
    /// Henge can't see what has the keyboard, so it must not submit anything by itself. Opening Terminal for them
    /// through Spotlight was tried: when Spotlight was slow the text went to a web search, and it could as easily
    /// have gone to a chat.
    static var setUpCommandText: String {
        "osascript -e 'do shell script \"mkdir -p /usr/local/bin && curl -fsSL http://192.168.64.1:8765/henge-agent -o /usr/local/bin/henge-agent && chmod +x /usr/local/bin/henge-agent && nohup /usr/local/bin/henge-agent >/tmp/henge-agent.log 2>&1 &\" with administrator privileges'"
    }

    static func typeSetUpCommand() async {
        await Keys.typeSlowly(setUpCommand)
    }
}


/// Forwards live iPad GPS coordinates into host/share.c for the guest Location agent.
final class LocationForwarder: NSObject, CLLocationManagerDelegate {
    static let shared = LocationForwarder()
    private let manager = CLLocationManager()
    private var active = false

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 5
    }

    func start() {
        DispatchQueue.main.async {
            self.active = true
            switch self.manager.authorizationStatus {
            case .notDetermined:
                self.manager.requestWhenInUseAuthorization()
            case .authorizedWhenInUse, .authorizedAlways:
                self.manager.startUpdatingLocation()
                if let loc = self.manager.location { self.push(loc) }
            default:
                break
            }
        }
    }

    func stop() {
        DispatchQueue.main.async {
            self.active = false
            self.manager.stopUpdatingLocation()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard active else { return }
        if manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways {
            manager.startUpdatingLocation()
            if let loc = manager.location { push(loc) }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard active, let loc = locations.last else { return }
        push(loc)
    }

    private func push(_ loc: CLLocation) {
        guard loc.horizontalAccuracy >= 0 else { return }
        henge_vm_set_location(
            loc.coordinate.latitude,
            loc.coordinate.longitude,
            loc.altitude,
            loc.horizontalAccuracy,
            loc.timestamp.timeIntervalSince1970
        )
    }
}


/// Bridges mDNS / Bonjour UDP multicast (224.0.0.251:5353) between iPadOS LAN and the guest VM.
final class MdnsBridge {
    static let shared = MdnsBridge()
    private let queue = DispatchQueue(label: "com.henge.mdns", qos: .utility)
    private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var recentHashes: [(hash: UInt64, time: UInt64)] = []
    private let hashLock = NSLock()

    private init() {}

    private func fnv1a(_ data: Data) -> UInt64 {
        var h: UInt64 = 14695981039346656037
        for b in data {
            h ^= UInt64(b)
            h &*= 1099511628211
        }
        return h
    }

    private func rememberOutgoing(_ data: Data) {
        let h = fnv1a(data)
        let now = DispatchTime.now().uptimeNanoseconds
        hashLock.lock()
        recentHashes.append((h, now))
        if recentHashes.count > 32 { recentHashes.removeFirst(recentHashes.count - 32) }
        hashLock.unlock()
    }

    private func isRecentEcho(_ data: Data) -> Bool {
        let h = fnv1a(data)
        let now = DispatchTime.now().uptimeNanoseconds
        hashLock.lock()
        defer { hashLock.unlock() }
        recentHashes.removeAll { now &- $0.time > 300_000_000 }
        return recentHashes.contains { $0.hash == h }
    }

    func start() {
        queue.async {
            if self.fd >= 0 { return }
            let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard sock >= 0 else { return }

            var yes: Int32 = 1
            setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(sock, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))

            var loop: UInt8 = 0
            setsockopt(sock, IPPROTO_IP, IP_MULTICAST_LOOP, &loop, socklen_t(MemoryLayout<UInt8>.size))

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = UInt16(5353).bigEndian
            addr.sin_addr = in_addr(s_addr: INADDR_ANY.bigEndian)

            let bindRes = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bindRes == 0 else {
                close(sock)
                return
            }

            var mreq = ip_mreq(
                imr_multiaddr: in_addr(s_addr: inet_addr("224.0.0.251")),
                imr_interface: in_addr(s_addr: INADDR_ANY.bigEndian)
            )
            setsockopt(sock, IPPROTO_IP, IP_ADD_MEMBERSHIP, &mreq, socklen_t(MemoryLayout<ip_mreq>.size))

            let flags = fcntl(sock, F_GETFL, 0)
            _ = fcntl(sock, F_SETFL, flags | O_NONBLOCK)

            self.fd = sock
            let src = DispatchSource.makeReadSource(fileDescriptor: sock, queue: self.queue)
            src.setEventHandler { [weak self] in
                self?.drainIncoming()
            }
            src.setCancelHandler {
                close(sock)
            }
            self.readSource = src
            src.resume()

            henge_vm_set_mdns_handler { ptr, len in
                guard let ptr = ptr, len > 0 else { return }
                let data = Data(bytes: ptr, count: Int(len))
                MdnsBridge.shared.sendToNetwork(data)
            }
        }
    }

    func stop() {
        henge_vm_set_mdns_handler(nil)
        queue.async {
            self.readSource?.cancel()
            self.readSource = nil
            self.fd = -1
        }
    }

    func sendToNetwork(_ data: Data) {
        rememberOutgoing(data)
        queue.async {
            guard self.fd >= 0 else { return }
            var dst = sockaddr_in()
            dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            dst.sin_family = sa_family_t(AF_INET)
            dst.sin_port = UInt16(5353).bigEndian
            dst.sin_addr = in_addr(s_addr: inet_addr("224.0.0.251"))
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                withUnsafePointer(to: &dst) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        _ = sendto(self.fd, base, data.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
    }

    private func drainIncoming() {
        guard fd >= 0 else { return }
        var buf = [UInt8](repeating: 0, count: 1500)
        var srcAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        while true {
            let n = withUnsafeMutablePointer(to: &srcAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(fd, &buf, buf.count, 0, $0, &addrLen)
                }
            }
            if n <= 0 { break }
            let data = Data(buf[0..<n])
            if isRecentEcho(data) { continue }
            let srcIP = srcAddr.sin_addr.s_addr
            let srcPort = UInt16(bigEndian: srcAddr.sin_port)
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                henge_vm_inject_mdns_ipv4(base, UInt32(data.count), srcIP, srcPort)
            }
        }
    }
}


/// Captures live iPad microphone PCM when the macOS guest starts stream 1 on virtio-snd.
final class MicForwarder {
    static let shared = MicForwarder()
    private let queue = DispatchQueue(label: "com.henge.mic", qos: .userInteractive)
    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?

    private init() {}

    func register() {
        henge_vm_set_mic_callbacks(
            { channels, format, rateHz in
                MicForwarder.shared.start(channels: channels, format: format, rateHz: rateHz)
                return 0
            },
            {
                MicForwarder.shared.stop()
            }
        )
    }

    func unregister() {
        henge_vm_set_mic_callbacks(nil, nil)
        stop()
    }

    func start(channels: UInt32, format: UInt32, rateHz: UInt32) {
        queue.async {
            self.stopLocked()
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                guard granted else { return }
                self.queue.async {
                    self.startLocked(channels: channels, format: format, rateHz: rateHz)
                }
            }
        }
    }

    func stop() {
        queue.async {
            self.stopLocked()
        }
    }

    private func startLocked(channels: UInt32, format: UInt32, rateHz: UInt32) {
        stopLocked()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers])
        try? session.setActive(true)

        let eng = AVAudioEngine()
        let input = eng.inputNode
        let hwFormat = input.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else { return }

        let commonFormat: AVAudioCommonFormat
        switch format {
        case 5: commonFormat = .pcmFormatInt16
        case 17: commonFormat = .pcmFormatInt32
        default: commonFormat = .pcmFormatFloat32
        }
        guard let dstFormat = AVAudioFormat(
            commonFormat: commonFormat,
            sampleRate: Double(rateHz),
            channels: AVAudioChannelCount(max(1, min(2, channels))),
            interleaved: true
        ) else { return }

        guard let conv = AVAudioConverter(from: hwFormat, to: dstFormat) else { return }
        self.converter = conv
        self.engine = eng

        input.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { [weak self] buffer, _ in
            guard let self = self, let conv = self.converter else { return }
            let ratio = dstFormat.sampleRate / hwFormat.sampleRate
            let outFrames = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: dstFormat, frameCapacity: outFrames) else { return }
            var error: NSError?
            var consumed = false
            conv.convert(to: outBuf, error: &error) { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return buffer
            }
            guard error == nil, outBuf.frameLength > 0 else { return }
            let byteCount = Int(outBuf.frameLength) * Int(dstFormat.streamDescription.pointee.mBytesPerFrame)
            if let int16Ptr = outBuf.int16ChannelData?[0] {
                _ = henge_vm_mic_push(int16Ptr, UInt32(byteCount))
            } else if let int32Ptr = outBuf.int32ChannelData?[0] {
                _ = henge_vm_mic_push(int32Ptr, UInt32(byteCount))
            } else if let floatPtr = outBuf.floatChannelData?[0] {
                _ = henge_vm_mic_push(floatPtr, UInt32(byteCount))
            }
        }

        do {
            try eng.start()
        } catch {
            stopLocked()
        }
    }

    private func stopLocked() {
        if let eng = engine {
            eng.inputNode.removeTap(onBus: 0)
            eng.stop()
        }
        engine = nil
        converter = nil
    }
}


/// Captures iPad front camera frames as MJPEG when macOS opens the UVC webcam.
final class CameraForwarder: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    static let shared = CameraForwarder()
    static let qualityKey = "henge.camera.quality"
    private let queue = DispatchQueue(label: "com.henge.camera", qos: .userInitiated)
    private var session: AVCaptureSession?
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var lastFrameNs: UInt64 = 0
    private var negotiatedFrameIndex: Int = 1
    private var pushedFrames: UInt64 = 0

    private override init() {
        super.init()
    }

    func register() {
        henge_vm_set_camera_callback { active in
            if active != 0 {
                CameraForwarder.shared.start(frameIndex: Int(active))
            } else {
                CameraForwarder.shared.stop()
            }
        }
    }

    func unregister() {
        henge_vm_set_camera_callback(nil)
        stop()
    }

    func start(frameIndex: Int = 1) {
        queue.async {
            if (1...3).contains(frameIndex) {
                self.negotiatedFrameIndex = frameIndex
            }
            if self.session != nil { return }
            let status = AVCaptureDevice.authorizationStatus(for: .video)
            HengeLog.log("camera", "UVC stream requested; auth status = \(status.rawValue)")
            if status == .notDetermined {
                AVCaptureDevice.requestAccess(for: .video) { granted in
                    HengeLog.log("camera", "camera access prompt result: \(granted)")
                    if granted {
                        self.queue.async { self.startLocked() }
                    }
                }
            } else if status == .authorized {
                self.startLocked()
            }
        }
    }

    func stop() {
        queue.async {
            self.stopLocked()
        }
    }

    func restartIfRunning() {
        queue.async {
            guard self.session != nil else { return }
            self.stopLocked()
            self.startLocked()
        }
    }

    private func selectedPreset() -> (AVCaptureSession.Preset, CGFloat) {
        let q = UserDefaults.standard.string(forKey: Self.qualityKey) ?? "1080p"
        switch q {
        case "480p":
            return (.vga640x480, 0.70)
        case "720p":
            return (.hd1280x720, 0.74)
        default:
            return (.hd1920x1080, 0.78)
        }
    }

    private func startLocked() {
        guard session == nil else { return }
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera],
            mediaType: .video,
            position: .front
        )
        guard let device = discovery.devices.first ?? AVCaptureDevice.default(for: .video) else {
            HengeLog.log("camera", "no front camera device available")
            return
        }
        guard let input = try? AVCaptureDeviceInput(device: device) else { return }

        let cap = AVCaptureSession()
        cap.automaticallyConfiguresApplicationAudioSession = false
        cap.beginConfiguration()
        let (desiredPreset, _) = selectedPreset()
        if cap.canSetSessionPreset(desiredPreset) {
            cap.sessionPreset = desiredPreset
        } else if cap.canSetSessionPreset(.hd1280x720) {
            cap.sessionPreset = .hd1280x720
        } else if cap.canSetSessionPreset(.vga640x480) {
            cap.sessionPreset = .vga640x480
        }
        if cap.canAddInput(input) {
            cap.addInput(input)
        }
        let out = AVCaptureVideoDataOutput()
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        out.alwaysDiscardsLateVideoFrames = true
        out.setSampleBufferDelegate(self, queue: queue)
        if cap.canAddOutput(out) {
            cap.addOutput(out)
        }
        if let conn = out.connection(with: .video), conn.isVideoOrientationSupported {
            conn.videoOrientation = .landscapeRight
        }
        cap.commitConfiguration()
        self.session = cap
        cap.startRunning()
    }

    private func stopLocked() {
        session?.stopRunning()
        session = nil
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = DispatchTime.now().uptimeNanoseconds
        if now &- lastFrameNs < 35_000_000 { return } /* cap at ~28 fps */
        lastFrameNs = now

        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        var ciImage = CIImage(cvPixelBuffer: pb)
        let targetSize: CGSize
        switch negotiatedFrameIndex {
        case 2: targetSize = CGSize(width: 1280, height: 720)
        case 3: targetSize = CGSize(width: 640, height: 480)
        default: targetSize = CGSize(width: 1920, height: 1080)
        }
        let srcExtent = ciImage.extent
        if srcExtent.width > 0 && srcExtent.height > 0 &&
            (Int(srcExtent.width) != Int(targetSize.width) || Int(srcExtent.height) != Int(targetSize.height)) {
            let scale = max(targetSize.width / srcExtent.width, targetSize.height / srcExtent.height)
            let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let cropX = scaled.extent.origin.x + (scaled.extent.width - targetSize.width) * 0.5
            let cropY = scaled.extent.origin.y + (scaled.extent.height - targetSize.height) * 0.5
            ciImage = scaled.cropped(to: CGRect(x: cropX, y: cropY, width: targetSize.width, height: targetSize.height))
                .transformed(by: CGAffineTransform(translationX: -cropX, y: -cropY))
        }
        let cs = CGColorSpaceCreateDeviceRGB()
        let (_, jpegQuality) = selectedPreset()
        guard let jpeg = ciContext.jpegRepresentation(of: ciImage, colorSpace: cs, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: jpegQuality]) else { return }
        jpeg.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            if henge_vm_camera_push(base, UInt32(jpeg.count)) != 0 {
                pushedFrames &+= 1
                if pushedFrames == 1 {
                    HengeLog.log("camera", "first UVC frame pushed (\(Int(targetSize.width))x\(Int(targetSize.height)), \(jpeg.count) B)")
                }
            }
        }
    }
}
