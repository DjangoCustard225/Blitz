// swift-tools-version: 6.2
import PackageDescription

let openssl = "\(Context.packageDirectory)/Vendor/openssl"
let headers = ["zsign", "zsign/common"]

let package = Package(
    name: "Blitz",
    platforms: [.iOS("26.0")],
    products: [.library(name: "Blitz", targets: ["Blitz"])],
    targets: [
        .target(name: "Blitz", dependencies: ["CZsign"]),
        // zsign (MIT) plus a statically built OpenSSL, for signing on the phone.
        .target(
            name: "CZsign",
            // zlib comes from the system, which is tuned for Apple chips.
            exclude: ["zsign/LICENSE"],
            cSettings: headers.map { .headerSearchPath($0) } + [.unsafeFlags(["-mcpu=apple-a12"])],
            cxxSettings: headers.map { .headerSearchPath($0) } + [.unsafeFlags(["-I\(openssl)/include", "-mcpu=apple-a12"])],
            linkerSettings: [.unsafeFlags(["-L\(openssl)/lib"]), .linkedLibrary("crypto"), .linkedLibrary("z"), .linkedLibrary("compression")]
        ),
    ],
    swiftLanguageModes: [.v5],
    cxxLanguageStandard: .cxx17
)
