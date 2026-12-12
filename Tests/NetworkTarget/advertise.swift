// 047: advertises the network target's computers over Bonjour, on this Mac only (research R5).
//
//     advertise [--address 192.168.1.20] "AFM Dev NAS=afm-dev-nas:14450" "AFM Dev Studio=afm-dev-studio:14451" …
//
// For each argument it registers, with kDNSServiceInterfaceIndexLocalOnly, host records `<host>.local.` → 127.0.0.1 and ::1
// (or, with `--address`, an A record for that IPv4 address: servers on another computer of the LAN)
// and an `_smb._tcp` service `<Name>` at `<host>.local.:<port>`. Nothing is sent on the network: only browsers on this
// Mac see them. It runs until killed (SIGTERM / SIGINT), which withdraws every registration.
// Test/dev only; never part of the app.
import Foundation
import dnssd

struct Advert {
    let name: String
    let host: String
    let port: UInt16

    init?(_ text: String) {
        let parts = text.split(separator: "=", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let hostPort = parts[1].split(separator: ":")
        guard hostPort.count == 2, let port = UInt16(hostPort[1]), !parts[0].isEmpty, !hostPort[0].isEmpty else {
            return nil
        }
        name = String(parts[0])
        host = String(hostPort[0]) + ".local."
        self.port = port
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("advertise: \(message)\n".utf8))
    exit(1)
}

var arguments = Array(CommandLine.arguments.dropFirst())
var remote: in_addr?
if arguments.first == "--address" {
    guard arguments.count > 1, inet_addr(arguments[1]) != INADDR_NONE else { fail("--address wants an IPv4 address") }
    remote = in_addr(s_addr: inet_addr(arguments[1]))
    arguments.removeFirst(2)
}
let adverts: [Advert] = arguments.map { text in
    guard let advert = Advert(text) else { fail("bad argument \(text) (want Name=host:port)") }
    return advert
}
if adverts.isEmpty { fail("nothing to advertise") }

var connection: DNSServiceRef?
guard DNSServiceCreateConnection(&connection) == kDNSServiceErr_NoError, let connection else {
    fail("can't reach mDNSResponder")
}
let localOnly = UInt32(kDNSServiceInterfaceIndexLocalOnly)
var records: [DNSRecordRef?] = []
var services: [DNSServiceRef?] = []
var signalSources: [DispatchSourceSignal] = []

for advert in adverts {
    // Both families: with only an A record every lookup waits ~5 s for the AAAA answer (research R7).
    // A remote server's ports are bound to its LAN IPv4 address only (research R13): its AAAA record is that address
    // IPv4-mapped (::ffff:a.b.c.d), so a lookup has its IPv6 answer at once and still connects over IPv4.
    var v4 = remote ?? in_addr(s_addr: inet_addr("127.0.0.1"))
    var v6 = in6addr_loopback
    if let remote {
        var mapped = [UInt8](repeating: 0, count: 16)
        mapped[10] = 0xff
        mapped[11] = 0xff
        withUnsafeBytes(of: remote.s_addr) { for (i, byte) in $0.enumerated() { mapped[12 + i] = byte } }
        v6 = mapped.withUnsafeBytes { $0.load(as: in6_addr.self) }
    }
    for (type, length, data) in [(kDNSServiceType_A, MemoryLayout<in_addr>.size, withUnsafeBytes(of: &v4) { Data($0) }),
                                 (kDNSServiceType_AAAA, MemoryLayout<in6_addr>.size, withUnsafeBytes(of: &v6) { Data($0) })] {
        var record: DNSRecordRef?
        let error = data.withUnsafeBytes { bytes in
            DNSServiceRegisterRecord(
                connection, &record, DNSServiceFlags(kDNSServiceFlagsShared), localOnly, advert.host, UInt16(type),
                UInt16(kDNSServiceClass_IN), UInt16(length), bytes.baseAddress, 120,
                { _, _, _, error, _ in
                    if error != kDNSServiceErr_NoError { fail("host record refused (\(error))") }
                }, nil)
        }
        if error != kDNSServiceErr_NoError { fail("host record \(advert.host) type \(type): \(error)") }
        records.append(record)
    }

    var service: DNSServiceRef? = connection
    let serviceError = DNSServiceRegister(
        &service, DNSServiceFlags(kDNSServiceFlagsShareConnection), localOnly, advert.name, "_smb._tcp", nil,
        advert.host, advert.port.bigEndian, 0, nil,
        { _, _, error, name, _, _, _ in
            if error != kDNSServiceErr_NoError { fail("service refused (\(error))") }
            print("advertised \(name.map { String(cString: $0) } ?? "?")")
            fflush(stdout)
        }, nil)
    if serviceError != kDNSServiceErr_NoError { fail("service \(advert.name): \(serviceError)") }
    services.append(service)
}

DNSServiceSetDispatchQueue(connection, .main)
for sig in [SIGTERM, SIGINT] {
    signal(sig, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    source.setEventHandler {
        DNSServiceRefDeallocate(connection) // withdraws every record and service on it
        exit(0)
    }
    source.resume()
    signalSources.append(source)
}
dispatchMain()
