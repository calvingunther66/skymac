import Accelerate
import Foundation

/// The vectors of the index, one row of `dimensions` floats each.
///
/// Rows that are in `vectors.bin` stay there. The file is mapped, so macOS reads a part when a search
/// needs it and can drop it again when memory is short. Only rows added since the file was written are
/// held in memory. With 200,000 rows that is about 400 MB less for the app.
///
/// The mapping is private: a change to a row copies its page and never reaches the file. The file is only
/// ever replaced by rename, which leaves an existing mapping intact.
final class VectorRows {
    private let dimensions: Int
    private var mapping: UnsafeMutableRawBufferPointer?
    private var mapped: UnsafeMutablePointer<Float>?
    private var mappedRows = 0
    private var added: [Float] = []

    var count: Int { mappedRows + added.count / dimensions }
    /// Rows held in the app's own memory.
    var countInMemory: Int { added.count / dimensions }

    init(dimensions: Int, vectors: [Float] = []) {
        precondition(dimensions > 0 && vectors.count % dimensions == 0, "vectors do not fill whole rows")
        self.dimensions = dimensions
        added = vectors
    }

    /// The `rows` rows that start `offset` bytes into `file`, which must be there in full.
    convenience init(file: URL, offset: Int, rows: Int, dimensions: Int) throws {
        self.init(dimensions: dimensions)
        guard rows > 0 else { return }
        let length = offset + rows * dimensions * MemoryLayout<Float>.stride
        guard Self.staysAttached(file) else {
            // Reading a mapped file on a disk that was pulled out would end the app.
            let data = try Data(contentsOf: file)
            guard data.count >= length else { throw VectorIndexFile.DecodeFailure.truncated }
            added = [Float](repeating: 0, count: rows * dimensions)
            added.withUnsafeMutableBytes { _ = data.copyBytes(to: $0, from: offset..<length) }
            return
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        guard try handle.seekToEnd() >= UInt64(length) else { throw VectorIndexFile.DecodeFailure.truncated }
        let start = mmap(nil, length, PROT_READ | PROT_WRITE, MAP_PRIVATE, handle.fileDescriptor, 0)
        guard let start, start != MAP_FAILED else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        mapping = UnsafeMutableRawBufferPointer(start: start, count: length)
        mapped = (start + offset).assumingMemoryBound(to: Float.self)
        mappedRows = rows
    }

    deinit {
        if let mapping { munmap(mapping.baseAddress, mapping.count) }
    }

    private static func staysAttached(_ file: URL) -> Bool {
        let volume = try? file.resourceValues(forKeys: [.volumeIsInternalKey, .volumeIsLocalKey])
        return volume?.volumeIsInternal == true && volume?.volumeIsLocal == true
    }

    func append(_ vector: [Float]) {
        precondition(vector.count == dimensions)
        added.append(contentsOf: vector)
    }

    subscript(row: Int) -> [Float] {
        get { withRow(row) { Array(UnsafeBufferPointer(start: $0, count: dimensions)) } }
        set {
            precondition(newValue.count == dimensions)
            withRow(row) { $0.update(from: newValue, count: dimensions) }
        }
    }

    /// Removes a row by moving the last one into its place.
    func remove(_ row: Int) {
        let last = count - 1
        if row != last { self[row] = self[last] }
        if added.isEmpty { mappedRows -= 1 } else { added.removeLast(dimensions) }
    }

    private func withRow<T>(_ row: Int, _ body: (UnsafeMutablePointer<Float>) -> T) -> T {
        precondition(row >= 0 && row < count, "no such row")
        if row < mappedRows, let mapped { return body(mapped + row * dimensions) }
        let start = (row - mappedRows) * dimensions
        return added.withUnsafeMutableBufferPointer { body($0.baseAddress! + start) }
    }

    /// The rows as at most two blocks of memory, in order.
    func forEachBlock(_ body: (UnsafeBufferPointer<Float>) throws -> Void) rethrows {
        if mappedRows > 0 { try body(UnsafeBufferPointer(start: mapped, count: mappedRows * dimensions)) }
        if !added.isEmpty { try added.withUnsafeBufferPointer(body) }
    }

    /// The dot product of every row with `query`.
    func scores(for query: [Float]) -> [Float] {
        precondition(query.count == dimensions)
        var scores = [Float](repeating: 0, count: count)
        var row = 0
        scores.withUnsafeMutableBufferPointer { out in
            forEachBlock { block in
                let rows = block.count / dimensions
                cblas_sgemv(CblasRowMajor, CblasNoTrans, Int32(rows), Int32(dimensions), 1, block.baseAddress!, Int32(dimensions),
                            query, 1, 0, out.baseAddress! + row, 1)
                row += rows
            }
        }
        return scores
    }
}
