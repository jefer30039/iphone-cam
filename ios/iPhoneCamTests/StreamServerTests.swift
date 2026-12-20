import Network
import XCTest
@testable import iPhoneCam

final class StreamServerTests: XCTestCase {
    private var server: StreamServer!
    private var client: NWConnection?

    override func tearDown() {
        client?.cancel()
        server?.stop()
        super.tearDown()
    }

    /// Arranca el servidor en un puerto libre y conecta un cliente local.
    private func startAndConnect() throws -> NWConnection {
        server = StreamServer(port: 0)
        let listening = expectation(description: "listening")
        let connected = expectation(description: "connected")
        listening.assertForOverFulfill = false
        connected.assertForOverFulfill = false
        let port = Locked<UInt16>(0)
        server.onEvent = { event in
            switch event {
            case .listening(let p):
                port.set(p)
                listening.fulfill()
            case .clientConnected:
                connected.fulfill()
            default:
                break
            }
        }
        try server.start()
        wait(for: [listening], timeout: 5)

        let client = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port.get())!, using: .tcp)
        self.client = client
        client.start(queue: .global())
        wait(for: [connected], timeout: 5)
        return client
    }

    private func receive(_ client: NWConnection, atLeast count: Int) -> Data {
        let received = Locked(Data())
        let done = expectation(description: "data")
        func loop() {
            client.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                if let data { received.withLock { $0.append(data) } }
                if received.get().count >= count {
                    done.fulfill()
                } else if !isComplete && error == nil {
                    loop()
                }
            }
        }
        loop()
        wait(for: [done], timeout: 5)
        return received.get()
    }

    func testDropsFramesUntilFirstKeyframe() throws {
        let client = try startAndConnect()
        XCTAssertTrue(server.hasClient)

        let p1 = Data([0, 0, 0, 1, 0x41, 0x01])
        let key = Data([0, 0, 0, 1, 0x65, 0x02])
        let p2 = Data([0, 0, 0, 1, 0x41, 0x03])
        server.send(p1, isKeyframe: false)
        server.send(key, isKeyframe: true)
        server.send(p2, isKeyframe: false)

        XCTAssertEqual(receive(client, atLeast: key.count + p2.count), key + p2)
    }

    func testRequestsKeyframeWhenClientConnects() throws {
        server = StreamServer(port: 0)
        let asked = expectation(description: "keyframe pedido")
        server.onClientConnected = { asked.fulfill() }
        let port = Locked<UInt16>(0)
        let listening = expectation(description: "listening")
        server.onEvent = { event in
            if case .listening(let p) = event { port.set(p); listening.fulfill() }
        }
        try server.start()
        wait(for: [listening], timeout: 5)

        let client = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port.get())!, using: .tcp)
        self.client = client
        client.start(queue: .global())
        wait(for: [asked], timeout: 5)
    }

    func testLoopbackIsReportedAsUSB() {
        XCTAssertEqual(StreamServer.describe(.hostPort(host: "127.0.0.1", port: 5000)), "USB")
        XCTAssertEqual(StreamServer.describe(.hostPort(host: "192.168.1.20", port: 5000)), "192.168.1.20")
    }
}
