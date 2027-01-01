import Foundation

struct Drawing {
    let command: UInt32
    var index = UInt32.max
    var rgba: UInt32 = 0xff453aff
    var width16: UInt32 = 48
    var points = [CapturePoint]()
    var fillRGBA: UInt32? = nil
    var aux: UInt32 = 0
    var text: String? = nil
    var mask: Data? = nil
    var maskWidth: UInt32 = 0
    var maskHeight: UInt32 = 0
}

struct EditorFrame {
    let size: PixelSize
    let version: UInt64
    let pixels: Data
    let layers: [UInt8]
    let assumedSRGB: Bool
}

// Only called on CaptureWorker. Data owns its budget reservation until the
// last image provider and any outstanding output comparison release it.
extension Bridge {
    func startEditing(_ t: Ticket, assumed: Bool) throws {
        try checked(capture_editor_start(session, t.raw, t.generation, assumed ? 1 : 0))
    }

    func openDocument(_ t: Ticket, _ url: URL) throws {
        try documentPath(url) { path, count in
            capture_editor_load(session, t.raw, t.generation, path, count)
        }
    }

    private func documentPath(_ url: URL, _ call: (UnsafePointer<UInt8>?,UInt64) -> Int32) throws {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              url.pathExtension == "capart" else { throw CaptureFailure(1) }
        let bytes = Array(url.path.utf8)
        try bytes.withUnsafeBufferPointer {
            try checked(call($0.baseAddress, UInt64($0.count)))
        }
    }

    func edit(_ t: Ticket, at version: UInt64, _ drawing: Drawing) throws {
        let extendsV2 = drawing.fillRGBA != nil || drawing.aux != 0 || drawing.text != nil
            || drawing.mask != nil || ![1, 2, 3, 4, 5, 6, 7].contains(Int(drawing.command))
        if !extendsV2 {
            var input = CaptureEdit(abi_major: CAPTURE_MAJOR, abi_minor: CAPTURE_MINOR,
                struct_size: UInt32(MemoryLayout<CaptureEdit>.size),
                command: drawing.command, index: drawing.index, rgba: drawing.rgba,
                width16: drawing.width16, reserved: 0, generation: t.generation,
                version: version, count: UInt64(drawing.points.count))
            try drawing.points.withUnsafeBufferPointer {
                try checked(capture_editor_apply(session, t.raw, &input, $0.baseAddress))
            }
            return
        }
        let textBytes = Data((drawing.text ?? "").utf8)
        let mask = drawing.mask ?? Data()
        var input = CaptureEditV2(
            abi_major: CAPTURE_MAJOR, abi_minor: CAPTURE_MINOR,
            struct_size: UInt32(MemoryLayout<CaptureEditV2>.size),
            command: drawing.command, index: drawing.index, rgba: drawing.rgba,
            fill_rgba: drawing.fillRGBA ?? 0, width16: drawing.width16,
            flags: drawing.fillRGBA != nil ? 1 : 0, aux: drawing.aux,
            reserved: 0, reserved2: 0, generation: t.generation, version: version,
            count: UInt64(drawing.points.count), text_len: UInt64(textBytes.count),
            mask_len: UInt64(mask.count), mask_width: drawing.maskWidth,
            mask_height: drawing.maskHeight, reserved3: 0, reserved4: 0
        )
        try drawing.points.withUnsafeBufferPointer { points in
            try textBytes.withUnsafeBytes { text in
                try mask.withUnsafeBytes { mask in
                    try checked(capture_editor_apply_v2(
                        session, t.raw, &input,
                        points.baseAddress, text.bindMemory(to: UInt8.self).baseAddress,
                        mask.bindMemory(to: UInt8.self).baseAddress
                    ))
                }
            }
        }
    }

    func preview(_ t: Ticket) throws -> EditorFrame {
        var info = CaptureEditorInfo()
        try checked(capture_editor_render(session, t.raw, t.generation,
                                           UInt32(MemoryLayout<CaptureEditorInfo>.size), &info))
        let size = try PixelSize(Int(info.width), Int(info.height))
        guard info.rgba_len == size.bytes, info.layers <= 4096 else { throw CaptureFailure(7) }
        var data = try allocatedBytes(size.bytes)
        var count: UInt64 = 0
        try data.withUnsafeMutableBytes {
            try checked(capture_result_copy_rgba(session, t.raw, t.generation,
                        $0.bindMemory(to: UInt8.self).baseAddress, UInt64($0.count), &count))
        }
        guard count == size.bytes else { throw CaptureFailure(8) }
        var layers = [UInt8](repeating: 0, count: Int(info.layers))
        try layers.withUnsafeMutableBufferPointer {
            try checked(capture_editor_layers(session, t.raw, t.generation,
                        $0.baseAddress, UInt64($0.count), &count))
        }
        guard count == info.layers else { throw CaptureFailure(8) }
        return EditorFrame(size: size, version: info.version, pixels: data, layers: layers,
                           assumedSRGB: info.assumed_srgb == 1)
    }

    // Each export gets a new token. Pin the reviewed frame until comparison
    // completes. The writer uses that very same Rust pixel buffer.
    func verifyPreview(_ t: Ticket, _ reviewed: EditorFrame) throws {
        let current = try preview(t)
        guard current.version == reviewed.version, current.size == reviewed.size,
              current.pixels == reviewed.pixels else { throw CaptureFailure(5) }
        try t.check()
    }

    func writeDocument(_ t: Ticket, to url: URL, version: UInt64, share: Bool) throws {
        try documentPath(url) { path, count in
            capture_editor_save(session, t.raw, t.generation, version,
                                UInt32(share ? SP_SHARE : SP_EDITABLE), path, count)
        }
    }

    func closeDocument() throws { try checked(capture_editor_close(session)) }
}
