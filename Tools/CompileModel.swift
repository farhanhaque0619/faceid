// Compiles a Core ML package without Xcode: CompileModel <in.mlpackage> <out.mlmodelc>
import CoreML

let input = URL(filePath: CommandLine.arguments[1]), output = URL(filePath: CommandLine.arguments[2])
let compiled = try MLModel.compileModel(at: input)
try? FileManager.default.removeItem(at: output)
try FileManager.default.moveItem(at: compiled, to: output)
