// Claude Link Installer: downloads the latest Claude Link ISO, checks it,
// and writes it to a USB drive you pick.
import SwiftUI
import AppKit
import CryptoKit
import UniformTypeIdentifiers

let repo = "MidasWall619/claude-link"

struct Disk: Identifiable, Hashable {
    let id: String        // e.g. "disk4"
    let name: String
    let size: Int64
    var label: String { "\(name) (\(id), \(fmtBytes(size)))" }
}

func fmtBytes(_ n: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
}

func run(_ path: String, _ args: [String]) -> Data {
    let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return Data() }
    let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); return d
}

func plist(_ d: Data) -> [String: Any] {
    (try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [String: Any] ?? [:]
}

/// External, physical, non-internal whole disks only.
func listDisks() -> [Disk] {
    let top = plist(run("/usr/sbin/diskutil", ["list", "-plist", "external", "physical"]))
    let ids = top["WholeDisks"] as? [String] ?? []
    return ids.compactMap { id in
        let info = plist(run("/usr/sbin/diskutil", ["info", "-plist", id]))
        if (info["Internal"] as? Bool) == true { return nil }
        if (info["VirtualOrPhysical"] as? String) == "Virtual" { return nil }
        let size = (info["TotalSize"] as? NSNumber ?? info["Size"] as? NSNumber)?.int64Value ?? 0
        let name = (info["MediaName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "USB drive"
        return Disk(id: id, name: name, size: size)
    }
}

func fileSize(_ url: URL) -> Int64 {
    let n = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
    return n?.int64Value ?? 0
}

func sha256(of url: URL, progress: (Double) -> Void) throws -> String {
    let h = try FileHandle(forReadingFrom: url); defer { try? h.close() }
    let total = Double(max(fileSize(url), 1))
    var hasher = SHA256(); var done = 0.0
    while let chunk = try h.read(upToCount: 8 << 20), !chunk.isEmpty {
        hasher.update(data: chunk); done += Double(chunk.count); progress(done / total)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

final class Downloader: NSObject, URLSessionDownloadDelegate {
    var onProgress: (Double) -> Void = { _ in }
    var cont: CheckedContinuation<URL, Error>?
    var dest: URL!
    func get(_ url: URL, to dest: URL) async throws -> URL {
        self.dest = dest
        let s = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        return try await withCheckedThrowingContinuation { c in
            cont = c; s.downloadTask(with: url).resume()
        }
    }
    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten w: Int64, totalBytesExpectedToWrite t: Int64) {
        if t > 0 { onProgress(Double(w) / Double(t)) }
    }
    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo loc: URL) {
        do {
            if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
                throw NSError(domain: "download", code: http.statusCode,
                              userInfo: [NSLocalizedDescriptionKey: "Download failed (HTTP \(http.statusCode))."])
            }
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: loc, to: dest)
            cont?.resume(returning: dest)
        } catch { cont?.resume(throwing: error) }
        cont = nil; s.finishTasksAndInvalidate()
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) {
        if let e { cont?.resume(throwing: e); cont = nil }
    }
}

@MainActor final class Model: ObservableObject {
    @Published var disks: [Disk] = []
    @Published var selectedID: String?
    @Published var iso: URL?
    @Published var isoNote = "Not downloaded yet"
    @Published var status = "Pick a USB drive, then press Flash."
    @Published var progress: Double? = nil
    @Published var busy = false
    @Published var done = false
    var timer: Timer?

    var selected: Disk? { disks.first { $0.id == selectedID } }
    var isoSize: Int64 {
        guard let iso else { return 0 }
        return fileSize(iso)
    }

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in if self?.busy == false { self?.refresh() } }
        }
    }

    func refresh() {
        Task.detached {
            let d = listDisks()
            await MainActor.run {
                self.disks = d
                if self.selectedID == nil || !d.contains(where: { $0.id == self.selectedID }) {
                    self.selectedID = d.count == 1 ? d[0].id : nil
                }
            }
        }
    }

    func chooseLocalISO() {
        let p = NSOpenPanel(); p.allowedContentTypes = [UTType(filenameExtension: "iso") ?? .diskImage]
        if p.runModal() == .OK, let u = p.url { iso = u; isoNote = "Using \(u.lastPathComponent) (\(fmtBytes(isoSize)))" }
    }

    func fail(_ msg: String) { status = msg; progress = nil; busy = false }

    /// Downloads the latest release ISO into ~/Library/Caches and checks its SHA-256.
    func ensureISO() async -> Bool {
        if iso != nil { return true }
        do {
            status = "Finding the latest Claude Link release..."
            let api = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!
            let (data, _) = try await URLSession.shared.data(from: api)
            let rel = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            let tag = rel["tag_name"] as? String ?? "latest"
            let assets = rel["assets"] as? [[String: Any]] ?? []
            func asset(_ n: String) -> URL? {
                (assets.first { $0["name"] as? String == n }?["browser_download_url"] as? String).flatMap(URL.init)
            }
            guard let isoURL = asset("claude-link.iso"), let shaURL = asset("claude-link.iso.sha256") else {
                fail("The latest release has no ISO yet."); return false
            }
            let (shaData, _) = try await URLSession.shared.data(from: shaURL)
            let want = String(decoding: shaData, as: UTF8.self).split(separator: " ").first.map(String.init) ?? ""
            let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("ClaudeLink", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent("claude-link-\(tag).iso")

            if !FileManager.default.fileExists(atPath: dest.path) {
                status = "Downloading Claude Link \(tag)..."
                let dl = Downloader()
                dl.onProgress = { p in Task { @MainActor in self.progress = p } }
                _ = try await dl.get(isoURL, to: dest)
            }
            status = "Checking the download..."; progress = 0
            let got = try await Task.detached {
                try sha256(of: dest) { p in Task { @MainActor in self.progress = p } }
            }.value
            guard got == want else {
                try? FileManager.default.removeItem(at: dest)
                fail("The download didn't match its checksum and was deleted. Press Flash to try again.")
                return false
            }
            iso = dest; isoNote = "Claude Link \(tag), checked (\(fmtBytes(isoSize)))"
            return true
        } catch {
            fail("Download failed: \(error.localizedDescription)"); return false
        }
    }

    func confirmAndFlash() {
        guard let disk = selected else { return }
        let a = NSAlert()
        a.messageText = "Erase \(disk.name)?"
        a.informativeText = "Everything on \(disk.label) will be deleted and replaced with Claude Link. This can't be undone."
        a.alertStyle = .critical
        a.addButton(withTitle: "Erase and Flash"); a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        Task { await flash(disk) }
    }

    func flash(_ disk: Disk) async {
        busy = true; done = false; progress = nil
        guard await ensureISO(), let iso else { busy = false; return }
        guard disk.size >= isoSize else { fail("\(disk.name) is too small for the ISO."); return }
        // Re-check right before writing that the target is still an external disk.
        guard listDisks().contains(where: { $0.id == disk.id }) else {
            fail("\(disk.name) was unplugged or is no longer an external disk."); return
        }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("claude-link-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let log = work.appendingPathComponent("dd.log"); FileManager.default.createFile(atPath: log.path, contents: nil)
        let script = work.appendingPathComponent("flash.sh")
        let q: (String) -> String = { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let sh = """
        #!/bin/sh
        set -e
        /usr/sbin/diskutil unmountDisk force /dev/\(disk.id)
        P=""; /bin/dd if=/dev/zero of=/dev/null count=1 status=progress 2>/dev/null && P="status=progress"
        /bin/dd if=\(q(iso.path)) of=/dev/r\(disk.id) bs=4m $P 2> \(q(log.path))
        /bin/sync
        /usr/sbin/diskutil eject /dev/\(disk.id) || true
        """
        try? sh.write(to: script, atomically: true, encoding: .utf8)

        status = "Writing to \(disk.name). Enter your Mac password when asked."
        let total = Double(isoSize)
        let poll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            guard let s = try? String(contentsOf: log, encoding: .utf8),
                  let last = s.components(separatedBy: CharacterSet(charactersIn: "\r\n"))
                      .last(where: { $0.contains("bytes") }),
                  let n = Double(last.trimmingCharacters(in: .whitespaces).split(separator: " ").first ?? "")
            else { return }
            Task { @MainActor in self.progress = min(n / total, 1); self.status = "Writing to \(disk.name)..." }
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "do shell script \"/bin/sh \" & quoted form of \"\(script.path)\" with administrator privileges"]
        let err = Pipe(); p.standardError = err
        let code: Int32 = await withCheckedContinuation { c in
            p.terminationHandler = { c.resume(returning: $0.terminationStatus) }
            do { try p.run() } catch { c.resume(returning: -1) }
        }
        poll.invalidate()
        try? FileManager.default.removeItem(at: work)
        if code == 0 {
            progress = 1; done = true; busy = false
            status = "Done. The USB drive was ejected. Plug it into the target PC and boot from it."
            refresh()
        } else {
            let e = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            fail(e.contains("-128") ? "Cancelled." : "Writing failed: \(e.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }
}

struct ContentView: View {
    @StateObject var m = Model()
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Claude Link Installer").font(.title).bold()
            Text("Makes a bootable USB that connects a PC to your Claude project.")
                .foregroundStyle(.secondary)

            GroupBox("1. Claude Link ISO") {
                HStack {
                    Text(m.isoNote).frame(maxWidth: .infinity, alignment: .leading)
                    Button("Use an ISO file…") { m.chooseLocalISO() }.disabled(m.busy)
                }.padding(4)
                Text("The latest release is downloaded and checked when you press Flash.")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox("2. USB drive") {
                HStack {
                    if m.disks.isEmpty {
                        Text("Plug in a USB drive (8 GB or more is plenty).").foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Picker("", selection: $m.selectedID) {
                            Text("Choose a drive").tag(String?.none)
                            ForEach(m.disks) { Text($0.label).tag(Optional($0.id)) }
                        }.labelsHidden().disabled(m.busy)
                    }
                    Button("Refresh") { m.refresh() }.disabled(m.busy)
                }.padding(4)
                Text("Only external drives are listed. Internal disks are never shown.")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox("3. Flash") {
                VStack(alignment: .leading, spacing: 10) {
                    if let p = m.progress { ProgressView(value: p) } else if m.busy { ProgressView().progressViewStyle(.linear) }
                    Text(m.status).foregroundStyle(m.done ? .green : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack {
                        Spacer()
                        Button(m.busy ? "Working…" : "Flash") { m.confirmAndFlash() }
                            .keyboardShortcut(.defaultAction)
                            .disabled(m.busy || m.selected == nil)
                    }
                }.padding(4)
            }

            Link("How to boot it", destination: URL(string: "https://github.com/\(repo)#boot-it")!).font(.callout)
        }
        .padding(24)
        .frame(width: 520)
    }
}

@main struct InstallerApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }.windowResizability(.contentSize)
    }
}
