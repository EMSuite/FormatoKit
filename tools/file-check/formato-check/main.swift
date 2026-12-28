// formato-check: reads files every way the kit can and says what it got. Not a product.
//   swift run -c release formato-check read <file>...    one line per way: read, refused with its words, or NO WORDS
//   swift run -c release formato-check damage <count> <skip> <file> [<file beside it>...]
//       the file damaged in every way of `Damage`, <count> of them overwritten bytes, starting after case <skip>; each case is named
//       before it runs, so a crash is run again with its number less one
//   swift run -c release formato-check scan <file>...    every pixel of a generated scan against its formula (ScanCheck.swift)
// Exit 1 when a refusal has no words or a pixel is wrong. A crash or a hang is the caller's to see: the way is named before it runs.
import Foundation
import FormatoFileCheck

let arguments = CommandLine.arguments.dropFirst()
guard let command = arguments.first, ["read", "scan", "damage"].contains(command), arguments.count >= 2 else {
    FileHandle.standardError.write(Data("usage: formato-check read|scan <file>... | damage <count> <skip> <file> [<file beside it>...]\n".utf8)); exit(2)
}
/// Written at once, so that the last line names the case a crash came from.
func say(_ line: String) { FileHandle.standardOutput.write(Data((line + "\n").utf8)) }
if command == "damage" {
    let rest = Array(arguments.dropFirst())
    guard rest.count >= 3, let count = Int(rest[0]), let skip = Int(rest[1]) else { exit(2) }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("formato-damage-\(ProcessInfo.processInfo.processIdentifier)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let subject = try DamageSubject(url: URL(fileURLWithPath: rest[2]), beside: Array(rest.dropFirst(3)))
    let findings = try subject.findings(in: folder, overwrites: count, skipping: skip) { say("CASE \($0) \($1)") }
    for finding in findings { say("FINDING \(finding)") }
    try FileManager.default.removeItem(at: folder)
    exit(findings.isEmpty ? 0 : 1)
}
var failed = false
for path in arguments.dropFirst() {
    let url = URL(fileURLWithPath: path)
    say("FILE \(path)")
    if command == "scan" {
        do { say("  " + (try ScanCheck.check(url: url))) } catch { say("  WRONG \(error.localizedDescription)"); failed = true }
        continue
    }
    for way in FileCheck.ways(url: url, started: { say("  \($0) ...") }) {
        let time = String(format: "%.2f s", way.seconds)
        switch way.answer {
        case .read(let arrays): say("  \(way.name): read \(arrays.count) in \(time)")
        case .refused(let words):
            let good = FileCheck.areWords(words)
            if !good { failed = true }
            say("  \(way.name): \(good ? "refused" : "NO WORDS") in \(time): \(words)")
        }
    }
}
exit(failed ? 1 : 0)
