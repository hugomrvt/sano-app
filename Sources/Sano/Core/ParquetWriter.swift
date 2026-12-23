import Foundation

/// Minimal, **self-contained** Apache Parquet writer (R-PARQUET) — no external
/// dependencies (the project is offline). It emits a genuinely spec-valid file:
/// `PAR1` magic, one row group, one PLAIN-encoded `DataPageV1` per column, and a
/// Thrift *compact-protocol* `FileMetaData` footer. Compression is `UNCOMPRESSED`
/// (codec 0) so no SNAPPY dependency is needed.
///
/// Scope: flat, **required** columns only — every column has max definition level 0
/// and max repetition level 0, so a V1 data page carries *only* the PLAIN-encoded
/// values (no repetition/definition levels are written, per the Parquet spec). That
/// is exactly the shape of the analytics export, which keeps the writer small and,
/// crucially, correct — files round-trip through pandas / pyarrow
/// (`pyarrow.parquet.read_table`) and DuckDB.
///
/// Schema (parity with the CSV export — the real data available on this export path
/// is aggregated, so `value` is materialised as the three aggregate columns):
///   `metric` INT32 · `ts` INT64 · `avg`/`min`/`max` DOUBLE · `labels` BYTE_ARRAY(UTF8)
enum ParquetWriter {

    /// One exported, fully-aggregated sample row.
    struct Row {
        let metric: Int32
        let ts: Int64
        let avg: Double
        let min: Double
        let max: Double
        let labels: String
    }

    // MARK: Public entry

    /// Serialize `rows` into a complete Parquet file (returned as raw bytes). An empty
    /// input still yields a valid file: schema-only, zero row groups, `num_rows = 0`.
    static func write(rows: [Row]) -> Data {
        var out = [UInt8]()
        out.append(contentsOf: Self.magic)            // leading "PAR1"

        // Encode every column's PLAIN payload up front.
        let columns = Self.columns
        let plains: [[UInt8]] = columns.map { col in
            var buf = [UInt8]()
            for row in rows { col.encode(row, &buf) }
            return buf
        }

        // Append one DataPageV1 (header + payload) per column, tracking offsets/sizes
        // so the footer can reference them precisely.
        var chunkOffsets = [Int64]()    // absolute byte offset of each page header
        var chunkTotalSizes = [Int64]() // page header + payload bytes
        if !rows.isEmpty {
            for plain in plains {
                let pageHeader = Self.encodeDataPageHeader(
                    valueCount: rows.count, payloadSize: plain.count)
                chunkOffsets.append(Int64(out.count))
                out.append(contentsOf: pageHeader)
                out.append(contentsOf: plain)
                chunkTotalSizes.append(Int64(pageHeader.count + plain.count))
            }
        }

        // Thrift-compact FileMetaData footer.
        let footer = Self.encodeFileMetaData(
            columns: columns,
            rowCount: rows.count,
            chunkOffsets: chunkOffsets,
            chunkTotalSizes: chunkTotalSizes)
        out.append(contentsOf: footer)

        // 4-byte little-endian footer length, then trailing "PAR1".
        appendLE32(UInt32(footer.count), to: &out)
        out.append(contentsOf: Self.magic)

        return Data(out)
    }

    // MARK: Column model

    /// Parquet physical types we emit (`parquet.thrift` `Type` enum).
    private enum PType: Int { case int32 = 1, int64 = 2, double = 5, byteArray = 6 }

    private struct Column: Sendable {
        let name: String
        let type: PType
        let isUTF8: Bool                       // emit ConvertedType.UTF8 on the schema element
        let encode: @Sendable (Row, inout [UInt8]) -> Void
    }

    private static let columns: [Column] = [
        Column(name: "metric", type: .int32, isUTF8: false) { r, b in appendLE32(UInt32(bitPattern: r.metric), to: &b) },
        Column(name: "ts",     type: .int64, isUTF8: false) { r, b in appendLE64(UInt64(bitPattern: r.ts), to: &b) },
        Column(name: "avg",    type: .double, isUTF8: false) { r, b in appendLE64(r.avg.bitPattern, to: &b) },
        Column(name: "min",    type: .double, isUTF8: false) { r, b in appendLE64(r.min.bitPattern, to: &b) },
        Column(name: "max",    type: .double, isUTF8: false) { r, b in appendLE64(r.max.bitPattern, to: &b) },
        Column(name: "labels", type: .byteArray, isUTF8: true) { r, b in
            let bytes = Array(r.labels.utf8)
            appendLE32(UInt32(bytes.count), to: &b)   // PLAIN BYTE_ARRAY: 4-byte LE length prefix
            b.append(contentsOf: bytes)
        },
    ]

    // MARK: Page header (Thrift compact)

    /// `PageHeader { type=DATA_PAGE; sizes; DataPageHeader{ num_values; PLAIN; RLE levels } }`.
    /// Levels use RLE *encoding ids* but, because the columns are required & flat, no
    /// level bytes are actually present in the page payload.
    private static func encodeDataPageHeader(valueCount: Int, payloadSize: Int) -> [UInt8] {
        var t = ThriftCompact()
        t.structBegin()
        t.writeI32(id: 1, Int32(PageType.dataPage.rawValue))     // type
        t.writeI32(id: 2, Int32(payloadSize))                    // uncompressed_page_size
        t.writeI32(id: 3, Int32(payloadSize))                    // compressed_page_size (== uncompressed)
        t.writeStructField(id: 5) { dp in                        // data_page_header
            dp.writeI32(id: 1, Int32(valueCount))                // num_values
            dp.writeI32(id: 2, Int32(Encoding.plain.rawValue))   // encoding
            dp.writeI32(id: 3, Int32(Encoding.rle.rawValue))     // definition_level_encoding
            dp.writeI32(id: 4, Int32(Encoding.rle.rawValue))     // repetition_level_encoding
        }
        t.structEnd()
        return t.bytes
    }

    // MARK: File metadata footer (Thrift compact)

    private static func encodeFileMetaData(
        columns: [Column], rowCount: Int,
        chunkOffsets: [Int64], chunkTotalSizes: [Int64]
    ) -> [UInt8] {
        var t = ThriftCompact()
        t.structBegin()

        t.writeI32(id: 1, 1)                                     // version

        // 2: schema — a flat group: root element + one element per column.
        t.writeListField(id: 2, elementType: .structType, count: columns.count + 1) { s in
            // Root group.
            s.structBegin()
            s.writeString(id: 4, "schema")                      // name
            s.writeI32(id: 5, Int32(columns.count))             // num_children
            s.structEnd()
            // Leaf columns.
            for col in columns {
                s.structBegin()
                s.writeI32(id: 1, Int32(col.type.rawValue))     // type
                s.writeI32(id: 3, Int32(Repetition.required.rawValue)) // repetition_type
                s.writeString(id: 4, col.name)                  // name
                if col.isUTF8 {
                    s.writeI32(id: 6, Int32(ConvertedType.utf8.rawValue)) // converted_type
                }
                s.structEnd()
            }
        }

        t.writeI64(id: 3, Int64(rowCount))                      // num_rows

        // 4: row_groups — one group, present only when there is data.
        let groupCount = rowCount > 0 ? 1 : 0
        t.writeListField(id: 4, elementType: .structType, count: groupCount) { groups in
            guard rowCount > 0 else { return }
            groups.structBegin()
            // 1: columns
            groups.writeListField(id: 1, elementType: .structType, count: columns.count) { chunks in
                for (i, col) in columns.enumerated() {
                    chunks.structBegin()
                    chunks.writeI64(id: 2, chunkOffsets[i])     // file_offset
                    chunks.writeStructField(id: 3) { meta in    // meta_data: ColumnMetaData
                        meta.writeI32(id: 1, Int32(col.type.rawValue))   // type
                        meta.writeListField(id: 2, elementType: .i32, count: 1) { enc in
                            enc.writeListI32Element(Int32(Encoding.plain.rawValue))
                        }                                                // encodings
                        meta.writeListField(id: 3, elementType: .binary, count: 1) { path in
                            path.writeListStringElement(col.name)
                        }                                                // path_in_schema
                        meta.writeI32(id: 4, Int32(CompressionCodec.uncompressed.rawValue)) // codec
                        meta.writeI64(id: 5, Int64(rowCount))            // num_values
                        meta.writeI64(id: 6, chunkTotalSizes[i])         // total_uncompressed_size
                        meta.writeI64(id: 7, chunkTotalSizes[i])         // total_compressed_size
                        meta.writeI64(id: 9, chunkOffsets[i])            // data_page_offset
                    }
                    chunks.structEnd()
                }
            }
            let totalBytes = chunkTotalSizes.reduce(0, +)
            groups.writeI64(id: 2, totalBytes)                  // total_byte_size
            groups.writeI64(id: 3, Int64(rowCount))             // num_rows
            groups.structEnd()
        }

        t.writeString(id: 6, "Sano minimal parquet-writer") // created_by

        t.structEnd()
        return t.bytes
    }

    // MARK: Parquet Thrift enums (subset)

    private enum PageType: Int { case dataPage = 0 }
    private enum Encoding: Int { case plain = 0, rle = 3 }
    private enum CompressionCodec: Int { case uncompressed = 0 }
    private enum Repetition: Int { case required = 0 }
    private enum ConvertedType: Int { case utf8 = 0 }

    private static let magic: [UInt8] = Array("PAR1".utf8)
}

// MARK: - Thrift compact-protocol writer

/// A focused Thrift *compact protocol* encoder — only the constructs the Parquet
/// footer needs (structs, i32/i64 fields, doubles, binary, lists of i32 / string /
/// struct). Field-id deltas are tracked per nested struct via a stack.
private struct ThriftCompact {
    var bytes = [UInt8]()
    private var lastFieldID: Int16 = 0
    private var fieldIDStack = [Int16]()

    /// Compact type ids carried in field/element headers.
    enum CType: UInt8 { case i32 = 5, i64 = 6, double = 7, binary = 8, list = 9, structType = 12 }

    // Struct framing.
    mutating func structBegin() {
        fieldIDStack.append(lastFieldID)
        lastFieldID = 0
    }
    mutating func structEnd() {
        bytes.append(0x00)  // STOP
        lastFieldID = fieldIDStack.removeLast()
    }

    // Field writers.
    mutating func writeI32(id: Int16, _ value: Int32) {
        writeFieldHeader(id: id, type: .i32)
        writeVarint(zigzag32(value))
    }
    mutating func writeI64(id: Int16, _ value: Int64) {
        writeFieldHeader(id: id, type: .i64)
        writeVarint(zigzag64(value))
    }
    mutating func writeString(id: Int16, _ value: String) {
        writeFieldHeader(id: id, type: .binary)
        let utf8 = Array(value.utf8)
        writeVarint(UInt64(utf8.count))
        bytes.append(contentsOf: utf8)
    }
    mutating func writeStructField(id: Int16, _ body: (inout ThriftCompact) -> Void) {
        writeFieldHeader(id: id, type: .structType)
        structBegin()
        body(&self)
        structEnd()
    }
    mutating func writeListField(
        id: Int16, elementType: CType, count: Int,
        _ body: (inout ThriftCompact) -> Void
    ) {
        writeFieldHeader(id: id, type: .list)
        writeListHeader(elementType: elementType, count: count)
        body(&self)
    }

    // List-element writers (no field header — elements are positional).
    mutating func writeListI32Element(_ value: Int32) { writeVarint(zigzag32(value)) }
    mutating func writeListStringElement(_ value: String) {
        let utf8 = Array(value.utf8)
        writeVarint(UInt64(utf8.count))
        bytes.append(contentsOf: utf8)
    }

    // MARK: Low level

    private mutating func writeFieldHeader(id: Int16, type: CType) {
        let delta = Int(id) - Int(lastFieldID)
        if delta > 0 && delta <= 15 {
            bytes.append(UInt8(delta << 4) | type.rawValue)
        } else {
            bytes.append(type.rawValue)          // long form: 0x0_ | type, then zigzag id
            writeVarint(zigzag16(id))
        }
        lastFieldID = id
    }

    private mutating func writeListHeader(elementType: CType, count: Int) {
        if count < 15 {
            bytes.append(UInt8(count << 4) | elementType.rawValue)
        } else {
            bytes.append(0xF0 | elementType.rawValue)
            writeVarint(UInt64(count))
        }
    }

    private mutating func writeVarint(_ value: UInt64) {
        var v = value
        while true {
            if v & ~0x7F == 0 { bytes.append(UInt8(v)); return }
            bytes.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
    }

    private func zigzag16(_ v: Int16) -> UInt64 { zigzag32(Int32(v)) }
    private func zigzag32(_ v: Int32) -> UInt64 {
        UInt64(UInt32(bitPattern: (v &<< 1) ^ (v >> 31)))
    }
    private func zigzag64(_ v: Int64) -> UInt64 {
        UInt64(bitPattern: (v &<< 1) ^ (v >> 63))
    }
}

// MARK: - Little-endian helpers

private func appendLE32(_ value: UInt32, to buf: inout [UInt8]) {
    buf.append(UInt8(value & 0xFF))
    buf.append(UInt8((value >> 8) & 0xFF))
    buf.append(UInt8((value >> 16) & 0xFF))
    buf.append(UInt8((value >> 24) & 0xFF))
}

private func appendLE64(_ value: UInt64, to buf: inout [UInt8]) {
    var v = value
    for _ in 0..<8 { buf.append(UInt8(v & 0xFF)); v >>= 8 }
}
