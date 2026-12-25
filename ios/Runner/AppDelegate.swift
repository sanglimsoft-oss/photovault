import CommonCrypto
import CryptoKit
import Flutter
import LocalAuthentication
import Photos
import PhotosUI
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let bridge = VaultBridge()
  private let crypto = CryptoBridge()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    excludeVaultFromBackup()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    bridge.register(engineBridge.applicationRegistrar.messenger())
    crypto.register(engineBridge.applicationRegistrar.messenger())
  }

  /// Keeps the vault out of iCloud and computer backups.
  private func excludeVaultFromBackup() {
    let files = FileManager.default
    guard let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    else { return }
    var vault = support.appendingPathComponent("vault", isDirectory: true)
    try? files.createDirectory(at: vault, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? vault.setResourceValues(values)
  }
}

/// SHA-256, PBKDF2 and HKDF for the vault, all from CryptoKit and CommonCrypto.
/// AES-GCM goes through cryptography_flutter, which uses CryptoKit.
final class CryptoBridge {
  private var hashes: [Int: SHA256] = [:]
  private var lastHash = 0

  func register(_ messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "app.photovault/crypto", binaryMessenger: messenger)
      .setMethodCallHandler { [weak self] call, result in
        self?.handle(call, result)
      }
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    func bytes(_ name: String) -> Data? { (args[name] as? FlutterStandardTypedData)?.data }
    func reply(_ data: Data) { result(FlutterStandardTypedData(bytes: data)) }
    let failed = FlutterError(code: "crypto", message: "\(call.method) failed", details: nil)

    switch call.method {
    case "sha256":
      guard let data = bytes("data") else { return result(failed) }
      reply(Data(SHA256.hash(data: data)))
    case "hashStart":
      lastHash += 1
      hashes[lastHash] = SHA256()
      result(lastHash)
    case "hashUpdate":
      guard let id = args["id"] as? Int, hashes[id] != nil, let data = bytes("data")
      else { return result(failed) }
      hashes[id]?.update(data: data)
      result(nil)
    case "hashFinish":
      guard let id = args["id"] as? Int, let hash = hashes.removeValue(forKey: id)
      else { return result(failed) }
      reply(Data(hash.finalize()))
    case "hkdf":
      guard let key = bytes("key"), let salt = bytes("salt"), let info = bytes("info"),
        let length = args["length"] as? Int
      else { return result(failed) }
      let derived = HKDF<SHA256>.deriveKey(
        inputKeyMaterial: SymmetricKey(data: key), salt: salt, info: info,
        outputByteCount: length)
      reply(derived.withUnsafeBytes { Data($0) })
    case "pbkdf2":
      guard let password = bytes("password"), let salt = bytes("salt"),
        let iterations = args["iterations"] as? Int, let length = args["length"] as? Int
      else { return result(failed) }
      // Slow on purpose, so not on the main thread.
      DispatchQueue.global(qos: .userInitiated).async {
        let key = Self.pbkdf2(password, salt, iterations, length)
        DispatchQueue.main.async {
          if let key = key { reply(key) } else { result(failed) }
        }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func pbkdf2(_ password: Data, _ salt: Data, _ iterations: Int, _ length: Int)
    -> Data?
  {
    // HMAC pads its key with zeros, so one zero byte is the empty password.
    let secret = password.isEmpty ? Data([0]) : password
    var out = [UInt8](repeating: 0, count: length)
    let status = secret.withUnsafeBytes { key in
      salt.withUnsafeBytes { salted in
        CCKeyDerivationPBKDF(
          CCPBKDFAlgorithm(kCCPBKDF2),
          key.bindMemory(to: CChar.self).baseAddress, key.count,
          salted.bindMemory(to: UInt8.self).baseAddress, salted.count,
          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations),
          &out, length)
      }
    }
    return status == Int32(kCCSuccess) ? Data(out) : nil
  }
}

private struct KeychainError: Error {
  let status: OSStatus
}

final class VaultBridge: NSObject, PHPickerViewControllerDelegate, UIDocumentPickerDelegate {
  private var pending: FlutterResult?
  private var providers: [String: NSItemProvider] = [:]
  private var saving = false

  func register(_ messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "app.photovault/native", binaryMessenger: messenger)
      .setMethodCallHandler { [weak self] call, result in
        self?.handle(call, result)
      }
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "deviceSecret":
      do {
        let secret = try deviceSecret(create: args["create"] as? Bool ?? false)
        result(secret.map { FlutterStandardTypedData(bytes: $0) })
      } catch {
        result(failure("secure storage is unavailable"))
      }
    case "pickMedia":
      pickMedia(result)
    case "materialize":
      materialize(args["ref"] as? String ?? "", result)
    case "deleteOriginals":
      deleteOriginals(args["items"] as? [[String: Any]] ?? [], result)
    case "pickFile":
      saving = false
      let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
      picker.delegate = self
      show(picker, result)
    case "saveFile":
      saving = true
      let url = URL(fileURLWithPath: args["path"] as? String ?? "")
      let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
      picker.delegate = self
      show(picker, result)
    case "bioAvailable":
      result(
        LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil))
    case "bioStore":
      guard let key = args["key"] as? FlutterStandardTypedData else { return result(false) }
      authenticate(args) { context in
        result(context != nil && self.storeBiometricKey(key.data))
      }
    case "bioRead":
      authenticate(args) { context in
        result(context.flatMap(self.readBiometricKey).map { FlutterStandardTypedData(bytes: $0) })
      }
    case "bioClear":
      SecItemDelete(item("biometric") as CFDictionary)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func failure(_ message: String) -> FlutterError {
    FlutterError(code: "native", message: message, details: nil)
  }

  private func take() -> FlutterResult? {
    defer { pending = nil }
    return pending
  }

  private func show(_ controller: UIViewController, _ result: @escaping FlutterResult) {
    let window = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .first { $0.isKeyWindow }
    var top = window?.rootViewController
    while let next = top?.presentedViewController { top = next }
    guard pending == nil, let presenter = top else {
      return result(failure("another window is open"))
    }
    pending = result
    // Swiping the sheet away would leave the call unanswered.
    controller.isModalInPresentation = true
    presenter.present(controller, animated: true)
  }

  private func inbox() throws -> URL {
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    let folder = caches.appendingPathComponent("pv/in", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  // MARK: Photos

  private func pickMedia(_ result: @escaping FlutterResult) {
    var configuration = PHPickerConfiguration(photoLibrary: .shared())
    configuration.selectionLimit = 0
    configuration.filter = .any(of: [.images, .videos])
    configuration.preferredAssetRepresentationMode = .current
    let picker = PHPickerViewController(configuration: configuration)
    picker.delegate = self
    providers = [:]
    show(picker, result)
  }

  private func typeIdentifier(_ provider: NSItemProvider) -> (id: String, video: Bool)? {
    let video = provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
    let wanted: UTType = video ? .movie : .image
    let id = provider.registeredTypeIdentifiers.first {
      UTType($0)?.conforms(to: wanted) == true
    }
    return id.map { ($0, video) }
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    var list: [[String: Any]] = []
    for picked in results {
      guard let type = typeIdentifier(picked.itemProvider) else { continue }
      let ref = picked.assetIdentifier ?? UUID().uuidString
      providers[ref] = picked.itemProvider
      let ext = UTType(type.id)?.preferredFilenameExtension ?? (type.video ? "mov" : "jpg")
      let name = "\(picked.itemProvider.suggestedName ?? "file").\(ext)"
      list.append(["ref": ref, "name": name, "video": type.video])
    }
    take()?(list)
  }

  private func materialize(_ ref: String, _ result: @escaping FlutterResult) {
    guard let provider = providers[ref], let type = typeIdentifier(provider) else {
      return result(failure("the item is gone"))
    }
    provider.loadFileRepresentation(forTypeIdentifier: type.id) { url, _ in
      // The file is removed when this block returns, so copy it now.
      var path: String?
      if let url = url, let folder = try? self.inbox() {
        let copy = folder.appendingPathComponent(UUID().uuidString)
        if (try? FileManager.default.copyItem(at: url, to: copy)) != nil { path = copy.path }
      }
      DispatchQueue.main.async {
        result(path ?? self.failure("could not read the item"))
      }
    }
  }

  /// Whether the library item is exactly the one file that was copied. Live
  /// Photos, edited photos and RAW pairs hold more than that and are kept.
  private func matches(_ asset: PHAsset, sha256: String, size: Int, done: @escaping (Bool) -> Void) {
    let resources = PHAssetResource.assetResources(for: asset)
    guard resources.count == 1, let resource = resources.first,
      resource.type == .photo || resource.type == .video
    else { return done(false) }
    let options = PHAssetResourceRequestOptions()
    options.isNetworkAccessAllowed = true
    var hash = SHA256()
    var total = 0
    PHAssetResourceManager.default().requestData(
      for: resource, options: options,
      dataReceivedHandler: { data in
        hash.update(data: data)
        total += data.count
      },
      completionHandler: { error in
        let digest = Data(hash.finalize()).base64EncodedString()
        done(error == nil && total == size && digest == sha256)
      })
  }

  private func deleteOriginals(_ items: [[String: Any]], _ result: @escaping FlutterResult) {
    PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
      let none: [String] = []
      guard status == .authorized || status == .limited else {
        return DispatchQueue.main.async { result(none) }
      }
      var expected: [String: (String, Int)] = [:]
      for item in items {
        if let ref = item["ref"] as? String, let sha = item["sha256"] as? String,
          let size = item["size"] as? Int
        {
          expected[ref] = (sha, size)
        }
      }
      let found = PHAsset.fetchAssets(withLocalIdentifiers: Array(expected.keys), options: nil)
      var assets: [PHAsset] = []
      found.enumerateObjects { asset, _, _ in assets.append(asset) }
      DispatchQueue.global(qos: .userInitiated).async {
        var verified: [PHAsset] = []
        for asset in assets {
          guard let (sha, size) = expected[asset.localIdentifier] else { continue }
          let wait = DispatchSemaphore(value: 0)
          self.matches(asset, sha256: sha, size: size) { same in
            if same { verified.append(asset) }
            wait.signal()
          }
          wait.wait()
        }
        if verified.isEmpty { return DispatchQueue.main.async { result(none) } }
        PHPhotoLibrary.shared().performChanges({
          PHAssetChangeRequest.deleteAssets(verified as NSArray)
        }) { ok, _ in
          DispatchQueue.main.async { result(ok ? verified.map(\.localIdentifier) : none) }
        }
      }
    }
  }

  // MARK: Files

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let reply = take() else { return }
    if saving { return reply(!urls.isEmpty) }
    guard let url = urls.first else { return reply(nil) }
    do {
      let copy = try inbox().appendingPathComponent(UUID().uuidString)
      try FileManager.default.moveItem(at: url, to: copy)
      reply(copy.path)
    } catch {
      reply(failure("could not read the file"))
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    guard let reply = take() else { return }
    if saving { reply(false) } else { reply(nil) }
  }

  // MARK: Keys

  private func item(_ account: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "app.photovault",
      kSecAttrAccount as String: account,
    ]
  }

  /// A stored value that cannot be read is an error, never replaced.
  private func deviceSecret(create: Bool) throws -> Data? {
    var query = item("device")
    query[kSecReturnData as String] = true
    var found: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &found)
    if status == errSecSuccess { return found as? Data }
    guard status == errSecItemNotFound else { throw KeychainError(status: status) }
    if !create { return nil }
    var bytes = [UInt8](repeating: 0, count: 32)
    let random = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
    guard random == errSecSuccess else { throw KeychainError(status: random) }
    var add = item("device")
    add[kSecValueData as String] = Data(bytes)
    add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    let added = SecItemAdd(add as CFDictionary, nil)
    guard added == errSecSuccess else { throw KeychainError(status: added) }
    return Data(bytes)
  }

  private func authenticate(_ args: [String: Any], done: @escaping (LAContext?) -> Void) {
    let context = LAContext()
    context.localizedCancelTitle = args["cancel"] as? String
    context.localizedFallbackTitle = ""
    context.evaluatePolicy(
      .deviceOwnerAuthenticationWithBiometrics,
      localizedReason: args["title"] as? String ?? "Unlock"
    ) { ok, _ in
      DispatchQueue.main.async { done(ok ? context : nil) }
    }
  }

  private func storeBiometricKey(_ key: Data) -> Bool {
    guard
      let access = SecAccessControlCreateWithFlags(
        nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, nil)
    else { return false }
    SecItemDelete(item("biometric") as CFDictionary)
    var add = item("biometric")
    add[kSecValueData as String] = key
    add[kSecAttrAccessControl as String] = access
    return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
  }

  private func readBiometricKey(_ context: LAContext) -> Data? {
    var query = item("biometric")
    query[kSecReturnData as String] = true
    query[kSecUseAuthenticationContext as String] = context
    var found: CFTypeRef?
    return SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess
      ? found as? Data : nil
  }
}
