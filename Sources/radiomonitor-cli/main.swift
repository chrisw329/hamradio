import Foundation
import RadioEngine

let usage = "usage: radiomonitor-cli devices"

switch CommandLine.arguments.dropFirst().first {
case "devices":
    for d in CoreAudioDeviceCatalog().devices() {
        print("\(d.name) | \(d.manufacturer) | in \(d.inputChannels) | out \(d.outputChannels) | \(Int(d.sampleRate)) | \(d.uid)")
    }
default:
    FileHandle.standardError.write(Data((usage + "\n").utf8))
    exit(64)
}
