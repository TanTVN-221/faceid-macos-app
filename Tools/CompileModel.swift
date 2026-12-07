import CoreML
import Foundation

let source = URL(fileURLWithPath: CommandLine.arguments[1])
let destination = URL(fileURLWithPath: CommandLine.arguments[2])
let compiled = try MLModel.compileModel(at: source)
defer { try? FileManager.default.removeItem(at: compiled) }
if FileManager.default.fileExists(atPath: destination.path) {
    _ = try FileManager.default.replaceItemAt(destination, withItemAt: compiled)
} else {
    try FileManager.default.moveItem(at: compiled, to: destination)
}
