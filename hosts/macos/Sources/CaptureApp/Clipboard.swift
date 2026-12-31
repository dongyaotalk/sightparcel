import AppKit

enum Clipboard {
    // All allocation and encoding has finished. Never queue the clear after winning.
    static func publish(_ data: Data, ticket: Ticket, to board: NSPasteboard = .general) throws {
        precondition(Thread.isMainThread)
        try checked(capture_clipboard_begin_commit(ticket.raw, ticket.generation))
        board.clearContents()
        let written = board.setData(data, forType: .png)
        try checked(capture_clipboard_finish(ticket.raw, ticket.generation, written ? 1 : 0))
    }

    // Explicit canonical HEX/RGB text copy isolated from image pasteboard formats.
    static func publishText(_ text: String, ticket: Ticket, to board: NSPasteboard = .general) throws {
        precondition(Thread.isMainThread)
        guard !text.isEmpty else { throw CaptureFailure(Int32(SP_INVALID)) }
        try checked(capture_clipboard_begin_commit(ticket.raw, ticket.generation))
        board.clearContents()
        let written = board.setString(text, forType: .string)
        try checked(capture_clipboard_finish(ticket.raw, ticket.generation, written ? 1 : 0))
    }
}
