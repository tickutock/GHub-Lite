import Darwin
import Foundation
import GHubCore

setvbuf(stdout, nil, _IONBF, 0)
let transport = HIDPPTransport()
do {
    try transport.open()
    let session = MouseSession(transport: transport)
    let shot = try await session.snapshot()
    print("snapshot \(shot.buttonNote) rate=\(shot.reportRateHertz ?? -1) lights=\(shot.lights.map { "\($0.effect.rawValue) \($0.brightness)" })")
} catch {
    FileHandle.standardError.write(Data("open failed: \(error)\n".utf8))
    Darwin.exit(1)
}
transport.close()
