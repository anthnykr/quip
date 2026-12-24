import CoreML
import Foundation

let resources = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for path in CommandLine.arguments.dropFirst(2) {
    let source = URL(fileURLWithPath: path)
    let name = source.deletingPathExtension().lastPathComponent
    let destination = resources.appendingPathComponent(name + ".mlmodelc")
    let compiled = try MLModel.compileModel(at: source)
    if FileManager.default.fileExists(atPath: destination.path) {
        try FileManager.default.removeItem(at: destination)
    }
    try FileManager.default.moveItem(at: compiled, to: destination)
}
