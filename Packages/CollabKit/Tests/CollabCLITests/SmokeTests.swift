import CollabCore
import Testing

@Test func sourceRefParsing() {
    #expect(SourceRef(parsing: "a/b.swift:3-9") == SourceRef(path: "a/b.swift", startLine: 3, endLine: 9))
    #expect(SourceRef(parsing: "a.md:4")?.formatted == "a.md:4")
}
