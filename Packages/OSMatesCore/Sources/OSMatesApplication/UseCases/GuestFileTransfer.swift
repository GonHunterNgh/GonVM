import Foundation
import OSMatesDomain

// No message carries more than one chunk (ADR-0016), so a file moves as chunks, several at a time.
extension VirtualMachineService {
    // Hands the file from `start` to `receive` in order, at most `limit` bytes, and returns whether it reached the end.
    public func readFile(
        _ path: String,
        in id: VirtualMachineID,
        from start: UInt64 = 0,
        limit: UInt64 = .max,
        receive: (Data) async throws -> Void
    ) async throws -> Bool {
        let chunk = UInt64(GuestFile.maximumChunk)
        var issued: UInt64 = 0
        var expected: UInt64 = 0
        var arrived: [UInt64: GuestFileChunk] = [:]
        let reachedEnd = try await withThrowingTaskGroup(of: (UInt64, GuestFileChunk).self) { group in
            func issue() {
                let offset = issued
                let length = Int(min(chunk, limit - offset))
                issued += UInt64(length)
                group.addTask { (offset, try await readFile(path, offset: start + offset, length: length, in: id)) }
            }
            for _ in 0..<GuestFile.transferDepth where issued < limit {
                issue()
            }
            while let (offset, piece) = try await group.next() {
                try Task.checkCancellation()
                arrived[offset] = piece
                while let next = arrived.removeValue(forKey: expected) {
                    try await receive(next.data)
                    expected += UInt64(next.data.count)
                    if next.isEnd {
                        group.cancelAll()
                        return true
                    }
                }
                if issued < limit {
                    issue()
                }
            }
            return false
        }
        if reachedEnd || expected < limit { return reachedEnd }
        // The file may end exactly at the limit; one more byte tells.
        return try await readFile(path, offset: start + expected, length: 1, in: id).data.isEmpty
    }

    // The first chunk creates the file, with its mode and owner; the rest follow several at a time. Returns the size.
    // Writes through a staging file and commits atomically via `file/commit` when the guest agent supports it,
    // falling back seamlessly to direct writes on legacy `0.2.0` agents.
    @discardableResult
    public func writeFile(
        _ path: String,
        mode: UInt16? = nil,
        owner: String? = nil,
        in id: VirtualMachineID,
        from next: () async throws -> Data?
    ) async throws -> UInt64 {
        try await writeFileWithDigest(path, mode: mode, owner: owner, in: id, from: next).bytes
    }

    // Same atomic staged upload as `writeFile`, additionally returning the SHA-256 digest when `file/commit`
    // computes it directly (avoiding a separate `file/digest` RPC re-read).
    public func writeFileWithDigest(
        _ path: String,
        mode: UInt16? = nil,
        owner: String? = nil,
        in id: VirtualMachineID,
        from next: () async throws -> Data?
    ) async throws -> (bytes: UInt64, digest: GuestFileDigest?) {
        let first = try await next() ?? Data()
        var pieces = Self.pieces(of: first)
        let firstPiece = pieces.isEmpty ? Data() : pieces.removeFirst()
        var staged = true
        var transferId: String? = Self.makeTransferID()
        do {
            try await writeFile(
                GuestFileWrite(
                    path: path, offset: 0, data: firstPiece, truncates: true, mode: mode, owner: owner, staged: true,
                    transferId: transferId),
                in: id)
        } catch where Self.isLegacyStageRejection(error) {
            // Try staged without transferId for older agents that know `staged` but not `transferId`,
            // then fall back to legacy direct writes if `staged` itself is rejected.
            transferId = nil
            do {
                try await writeFile(
                    GuestFileWrite(
                        path: path, offset: 0, data: firstPiece, truncates: true, mode: mode, owner: owner,
                        staged: true),
                    in: id)
            } catch where Self.isLegacyStageRejection(error) {
                staged = false
                try await writeFile(
                    GuestFileWrite(
                        path: path, offset: 0, data: firstPiece, truncates: true, mode: mode, owner: owner,
                        staged: false),
                    in: id)
            }
        }
        var offset = UInt64(min(first.count, GuestFile.maximumChunk))
        var singleBatch = true
        let writeStaged = staged
        let writeTransferId = transferId
        try await withThrowingTaskGroup(of: Void.self) { group in
            var running = 0
            while true {
                try Task.checkCancellation()
                if pieces.isEmpty {
                    guard let data = try await next() else { break }
                    singleBatch = false
                    pieces = Self.pieces(of: data)
                    continue
                }
                if running == GuestFile.transferDepth {
                    try await group.next()
                    running -= 1
                }
                let piece = pieces.removeFirst()
                let at = offset
                offset += UInt64(piece.count)
                group.addTask {
                    try await writeFile(
                        GuestFileWrite(
                            path: path, offset: at, data: piece, truncates: false, staged: writeStaged,
                            transferId: writeTransferId),
                        in: id)
                }
                running += 1
            }
            try await group.waitForAll()
        }
        var digest: GuestFileDigest?
        if staged {
            do {
                digest = try await commitFileDigest(path, mode: mode, in: id)
            } catch where singleBatch && Self.isLegacyStageRejection(error) {
                try await writeLegacy(first, to: path, mode: mode, owner: owner, in: id)
            }
        }
        return (offset, digest)
    }

    private static func makeTransferID() -> String {
        String(UInt64.random(in: 1...UInt64.max), radix: 16)
    }

    private func writeLegacy(
        _ data: Data, to path: String, mode: UInt16?, owner: String?, in id: VirtualMachineID
    ) async throws {
        var pieces = Self.pieces(of: data)
        let firstPiece = pieces.isEmpty ? Data() : pieces.removeFirst()
        try await writeFile(
            GuestFileWrite(
                path: path, offset: 0, data: firstPiece, truncates: true, mode: mode, owner: owner, staged: false),
            in: id)
        var offset = UInt64(firstPiece.count)
        try await withThrowingTaskGroup(of: Void.self) { group in
            var running = 0
            for piece in pieces {
                try Task.checkCancellation()
                if running == GuestFile.transferDepth {
                    try await group.next()
                    running -= 1
                }
                let at = offset
                offset += UInt64(piece.count)
                group.addTask {
                    try await writeFile(
                        GuestFileWrite(path: path, offset: at, data: piece, truncates: false, staged: false), in: id)
                }
                running += 1
            }
            try await group.waitForAll()
        }
    }

    private static func isLegacyStageRejection(_ error: any Error) -> Bool {
        switch error {
        case ServiceError.guestFeatureUnavailable:
            return true
        case ServiceError.guestRequestFailed(let message):
            let lower = message.lowercased()
            return lower.contains("unknown field")
                || lower.contains("unknown method")
                || lower.contains("method not found")
        default:
            return false
        }
    }

    private static func pieces(of data: Data) -> [Data] {
        stride(from: 0, to: data.count, by: GuestFile.maximumChunk).map { start in
            Data(data[data.startIndex + start..<data.startIndex + min(start + GuestFile.maximumChunk, data.count)])
        }
    }
}
