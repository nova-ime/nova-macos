import AppKit

final class WordService: NSObject {
    @objc func addWubiWord(_ pasteboard: NSPasteboard, userData: String?, error errorMessage: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else {
            errorMessage.pointee = "请先选中要加入五笔词库的文字。"
            return
        }
        do {
            try submit(text)
        } catch {
            errorMessage.pointee = error.localizedDescription as NSString
        }
    }

    func submit(_ selection: String) throws {
        guard let url = Bundle.main.url(forResource: "word", withExtension: "rb") else {
            throw CocoaError(.fileNoSuchFile)
        }
        guard selection.utf8.count <= 1024 else {
            throw NSError(domain:"NovaWubiWords", code:1, userInfo:[NSLocalizedDescriptionKey:"请选中单个词条。"])
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath:"/usr/bin/ruby")
        process.arguments = [url.path]
        let input = Pipe()
        process.standardInput = input
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: Data(selection.utf8))
        try input.fileHandleForWriting.close()
    }
}
let app = NSApplication.shared
let provider = WordService()
app.servicesProvider = provider
app.run()
