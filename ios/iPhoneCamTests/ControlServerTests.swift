import Network
import XCTest
@testable import iPhoneCam

final class ControlServerTests: XCTestCase {
    private var server: ControlServer!
    private var client: NWConnection?

    private let state = ControlState(lens: .wide, lenses: [.ultraWide, .wide, .front], zoom: 1, maxZoom: 8,
                                     torch: false, hasTorch: true, locked: false,
                                     exposure: 0, minExposure: -3, maxExposure: 3,
                                     resolution: .hd1080, activeResolution: .hd720)

    override func tearDown() {
        client?.cancel()
        server?.stop()
        super.tearDown()
    }

    private func startAndConnect(onCommand: @escaping (ControlCommand) -> Void = { _ in }) throws -> NWConnection {
        server = ControlServer(port: 0)
        let port = Locked<UInt16>(0)
        let listening = expectation(description: "listening")
        server.onListening = { port.set($0); listening.fulfill() }
        server.onCommand = onCommand
        try server.start()
        server.publish(state)
        wait(for: [listening], timeout: 5)

        let client = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port.get())!, using: .tcp)
        self.client = client
        client.start(queue: .global())
        return client
    }

    private func receiveLine(_ client: NWConnection) -> Data {
        let buffer = Locked(LineBuffer())
        let line = Locked(Data())
        let done = expectation(description: "línea")
        func loop() {
            client.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, isComplete, error in
                if let data, let first = buffer.withLock({ $0.append(data) })?.first {
                    line.set(first)
                    done.fulfill()
                } else if !isComplete && error == nil {
                    loop()
                }
            }
        }
        loop()
        wait(for: [done], timeout: 5)
        return line.get()
    }

    func testSendsStateOnConnect() throws {
        let line = receiveLine(try startAndConnect())
        XCTAssertEqual(try JSONDecoder().decode(ControlState.self, from: line), state)
    }

    func testReceivesCommandSplitAcrossPackets() throws {
        let received = expectation(description: "comando")
        let command = Locked<ControlCommand?>(nil)
        let client = try startAndConnect { command.set($0); received.fulfill() }
        _ = receiveLine(client)
        client.send(content: Data(#"{"lens":"front","#.utf8), completion: .contentProcessed { _ in
            client.send(content: Data("\"zoom\":2.5}\n".utf8), completion: .contentProcessed { _ in })
        })
        wait(for: [received], timeout: 5)
        XCTAssertEqual(command.get(), ControlCommand(lens: .front, zoom: 2.5))
    }

    func testRejectsInvalidCommand() throws {
        let client = try startAndConnect { _ in XCTFail("no debía aceptarse") }
        _ = receiveLine(client)
        client.send(content: Data("{\"lens\":\"periscopio\"}\n".utf8), completion: .contentProcessed { _ in })
        XCTAssertTrue(String(decoding: receiveLine(client), as: UTF8.self).contains("error"))
    }

    func testLineBuffer() {
        var buffer = LineBuffer()
        XCTAssertEqual(buffer.append(Data("a\n\nb".utf8)), [Data("a".utf8)])
        XCTAssertEqual(buffer.append(Data("c\n".utf8)), [Data("bc".utf8)])
        XCTAssertNil(buffer.append(Data(count: LineBuffer.maxLength + 1)))
    }
}
