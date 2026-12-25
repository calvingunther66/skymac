import Foundation

/// Gemma's tokenizer, read in place from the tables that `uv run frame-model export` writes. As Swift
/// dictionaries, its half a million merges would take more memory than the model.
struct WordPieces: @unchecked Sendable {
    private let data: Data
    private let letterCount: Int
    private let mergeCount: Int
    private let special: [(text: [Unicode.Scalar], id: UInt32)]

    private var bytesStart: Int { 16 + letterCount * 8 }
    private var mergesStart: Int { bytesStart + 1024 }

    struct Unusable: Error { let reason: String }

    init(data: Data, special: [String: UInt32]) throws {
        guard data.count >= 16 else { throw Unusable(reason: "tokenizer too short") }
        func header(_ n: Int) -> UInt32 { data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: n * 4, as: UInt32.self)) } }
        guard header(0) == 0x534B_544B else { throw Unusable(reason: "not a tokenizer") }
        self.data = data
        letterCount = Int(header(1))
        mergeCount = Int(header(2))
        self.special = special.map { (Array($0.key.unicodeScalars), $0.value) }.sorted { $0.text.count > $1.text.count }
        guard data.count == 16 + letterCount * 8 + 1024 + mergeCount * 16 else { throw Unusable(reason: "tokenizer has the wrong size") }
    }

    func ids(of text: String) -> [UInt32] {
        data.withUnsafeBytes { raw in
            var out: [UInt32] = [], run: [Unicode.Scalar] = []
            let scalars = Array(text.unicodeScalars)
            var at = 0
            while at < scalars.count {
                if let found = special.first(where: { scalars[at...].starts(with: $0.text) }) {
                    out += merged(run, raw)
                    run = []
                    out.append(found.id)
                    at += found.text.count
                } else {
                    run.append(scalars[at] == " " ? "\u{2581}" : scalars[at])
                    at += 1
                }
            }
            return out + merged(run, raw)
        }
    }

    /// Joins the pair that was learned first, over and over, until no pair is known.
    private func merged(_ scalars: [Unicode.Scalar], _ raw: UnsafeRawBufferPointer) -> [UInt32] {
        var ids: [UInt32] = []
        ids.reserveCapacity(scalars.count)
        for scalar in scalars {
            if let id = letter(scalar.value, raw) {
                ids.append(id)
            } else {
                ids += UTF8.encode(scalar)!.map { word(raw, bytesStart + Int($0) * 4) }
            }
        }
        guard ids.count > 1 else { return ids }
        var pairs = (0..<ids.count - 1).map { merge(ids[$0], ids[$0 + 1], raw) }
        while true {
            var best = -1, rank = UInt32.max
            for (n, pair) in pairs.enumerated() where pair.rank < rank { (best, rank) = (n, pair.rank) }
            guard best >= 0 else { return ids }
            ids[best] = pairs[best].id
            ids.remove(at: best + 1)
            pairs.remove(at: best)
            if best > 0 { pairs[best - 1] = merge(ids[best - 1], ids[best], raw) }
            if best < pairs.count { pairs[best] = merge(ids[best], ids[best + 1], raw) }
        }
    }

    private func word(_ raw: UnsafeRawBufferPointer, _ offset: Int) -> UInt32 {
        UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
    }

    private func letter(_ value: UInt32, _ raw: UnsafeRawBufferPointer) -> UInt32? {
        var low = 0, high = letterCount
        while low < high {
            let middle = (low + high) / 2
            if word(raw, 16 + middle * 8) < value { low = middle + 1 } else { high = middle }
        }
        return low < letterCount && word(raw, 16 + low * 8) == value ? word(raw, 20 + low * 8) : nil
    }

    /// Rank `max` means that the two never join.
    private func merge(_ a: UInt32, _ b: UInt32, _ raw: UnsafeRawBufferPointer) -> (rank: UInt32, id: UInt32) {
        let wanted = UInt64(a) << 32 | UInt64(b)
        func pair(_ n: Int) -> UInt64 { UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: mergesStart + n * 16, as: UInt64.self)) }
        var low = 0, high = mergeCount
        while low < high {
            let middle = (low + high) / 2
            if pair(middle) < wanted { low = middle + 1 } else { high = middle }
        }
        guard low < mergeCount, pair(low) == wanted else { return (.max, 0) }
        return (word(raw, mergesStart + low * 16 + 8), word(raw, mergesStart + low * 16 + 12))
    }
}
