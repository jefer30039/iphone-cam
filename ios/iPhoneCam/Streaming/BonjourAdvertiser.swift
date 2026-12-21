import Foundation

/// Anuncia el servidor en la red local para que el receptor lo encuentre sin escribir la IP.
///
/// Va separado del `NWListener` a propósito: si iOS rechaza el anuncio, un listener con
/// `service` falla entero y se llevaría también la conexión por USB.
/// Usar desde el hilo principal (`NetService` necesita su run loop).
final class BonjourAdvertiser: NSObject, NetServiceDelegate {
    /// Dentro de LiveContainer valen los `NSBonjourServices` de LiveContainer, que no incluyen
    /// `_iphonecam._tcp` pero sí `_http._tcp`; el receptor lo reconoce por el TXT `app=iphonecam`.
    static let serviceTypes = ["_iphonecam._tcp", "_http._tcp"]
    static let serviceName = "iPhone Cam"
    static let txtRecord = ["app": Data("iphonecam".utf8)]

    var onPublished: ((String) -> Void)?

    private var services: [NetService] = []

    func start(port: UInt16) {
        stop()
        services = Self.serviceTypes.map { type in
            let service = NetService(domain: "", type: type, name: Self.serviceName, port: Int32(port))
            service.delegate = self
            service.setTXTRecord(NetService.data(fromTXTRecord: Self.txtRecord))
            service.publish()
            return service
        }
    }

    func stop() {
        services.forEach { $0.stop() }
        services = []
    }

    func netServiceDidPublish(_ sender: NetService) {
        onPublished?(sender.type)
    }

    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        NSLog("Bonjour: no se pudo anunciar %@: %@", sender.type, errorDict)
    }
}
