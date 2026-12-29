//
//  MetadataTests.swift
//  `FormatoMetadata`: the entries in the order they came, one for each key, and found in the same time however many there are.
//

import Testing
import FormatoCore

struct MetadataTests {
    private func entry(_ key: String, _ value: Double) -> FormatoMetadataEntry {
        FormatoMetadataEntry(key: key, value: .number(value), units: nil, provenance: FormatoProvenance(file: "a", source: key, rule: "test"))
    }

    @Test func aKeyHasOneEntryInItsPlace() {
        var metadata = FormatoMetadata([entry("b", 1), entry("a", 2), entry("b", 3)])
        #expect(metadata.keys == ["b", "a"])
        #expect(metadata["b"]?.value == .number(3) && metadata["a"]?.value == .number(2) && metadata["c"] == nil)
        metadata.set(entry("c", 4))
        metadata.set(entry("a", 5))
        #expect(metadata.keys == ["b", "a", "c"] && metadata["a"]?.value == .number(5))
        #expect(metadata == FormatoMetadata([entry("b", 3), entry("a", 5), entry("c", 4)]))
        #expect(metadata != FormatoMetadata([entry("a", 5), entry("b", 3), entry("c", 4)]))
    }

    /// Looking through all entries for each new one took minutes here (FormatoKit#231).
    @Test(.timeLimit(.minutes(1))) func manyEntriesAreAddedInTime() {
        let count = 400_000
        var metadata = FormatoMetadata()
        for index in 0 ..< count { metadata.set(entry("key \(index)", Double(index))) }
        #expect(metadata.entries.count == count && metadata["key 399999"]?.value == .number(399_999))
    }
}
