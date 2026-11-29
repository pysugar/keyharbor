import AppKit

@MainActor
public final class PrivateClipboard {
    private let board: NSPasteboard
    private var ownedCount: Int?
    private var expiry: Task<Void, Never>?

    public init(board: NSPasteboard = .general) { self.board = board }

    public func copy(_ text: String, seconds: Int, validUntil: Date? = nil) -> Bool {
        let deadline = min(Date.now.addingTimeInterval(Double(seconds)), validUntil ?? .distantFuture)
        if let validUntil, validUntil <= .now { return false }
        expiry?.cancel()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        item.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
        board.prepareForNewContents(with: .currentHostOnly)
        guard board.writeObjects([item]) else { ownedCount = nil; return false }
        ownedCount = board.changeCount
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) } catch { return }
            self?.clearOwned()
        }
        return true
    }

    public func clearOwned() {
        expiry?.cancel()
        expiry = nil
        if let ownedCount, board.changeCount == ownedCount { board.clearContents() }
        ownedCount = nil
    }
}
