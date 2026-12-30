import CoreText
import Foundation

#if os(iOS)
  import Flutter
#else
  import FlutterMacOS
#endif

/// Fonts that are installed on the iPad and on the Mac, whose project uses this
/// file too. Counterpart of `lib/platform/system_fonts.dart`.
///
/// Those of iPadOS are always there. The ones that someone has installed with
/// other apps need the permission in `Runner.entitlements`, and iPadOS only
/// gives those that an app asks for by name. The Mac gives all of them.
enum InstalledFonts {
  /// Some fonts for Chinese are larger than everything else in the app. The
  /// canvas has them anyway, only converting their text to paths does not work.
  private static let limit = 64 << 20

  static func attach(to messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "punktir/fonts", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "tables":
        let family = call.arguments as? String ?? ""
        DispatchQueue.global(qos: .userInitiated).async {
          let fonts = styles(of: family)
          DispatchQueue.main.async { result(fonts) }
        }
      case "families":
        DispatchQueue.global(qos: .userInitiated).async {
          let found = families()
          DispatchQueue.main.async { result(found) }
        }
      #if os(iOS)
        case "ask":
          ask(for: call.arguments as? [String] ?? [], result)
      #endif
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func descriptor(_ family: String) -> CTFontDescriptor {
    CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
  }

  /// What Apple calls the weights from 100 to 900.
  private static let weights = [-0.8, -0.6, -0.4, 0, 0.23, 0.3, 0.4, 0.56, 0.62]

  /// Every family with its styles, each one as its weight and 1 if it is italic.
  private static func families() -> [String: [[Int]]] {
    let all = CTFontCollectionCreateFromAvailableFonts(nil)
    let found = CTFontCollectionCreateMatchingFontDescriptors(all) as? [CTFontDescriptor] ?? []
    var normal: [String: Set<[Int]>] = [:]
    var narrow: [String: Set<[Int]>] = [:]
    for style in found {
      guard let family = CTFontDescriptorCopyAttribute(style, kCTFontFamilyNameAttribute) as? String,
        let traits = CTFontDescriptorCopyAttribute(style, kCTFontTraitsAttribute) as? [String: Any]
      else { continue }
      let weight = (traits[kCTFontWeightTrait as String] as? NSNumber)?.doubleValue ?? 0
      let width = (traits[kCTFontWidthTrait as String] as? NSNumber)?.doubleValue ?? 0
      let symbolic = (traits[kCTFontSymbolicTrait as String] as? NSNumber)?.uint32Value ?? 0
      let isItalic = CTFontSymbolicTraits(rawValue: symbolic).contains(.traitItalic)
      let nearest = weights.indices.min {
        abs(weights[$0] - weight) < abs(weights[$1] - weight)
      }!
      let cut = [(nearest + 1) * 100, isItalic ? 1 : 0]
      if abs(width) < 0.01 {
        normal[family, default: []].insert(cut)
      } else {
        narrow[family, default: []].insert(cut)
      }
    }
    // A file only knows weight and slant. Condensed styles count if there is
    // nothing else.
    return narrow.merging(normal) { _, cuts in cuts }.mapValues { Array($0) }
  }

  #if os(iOS)
    /// Answers with the families that are not installed.
    private static func ask(for families: [String], _ result: @escaping FlutterResult) {
      CTFontManagerRequestFonts(families.map(descriptor) as CFArray) { missing in
        let names = (missing as? [CTFontDescriptor] ?? []).compactMap {
          CTFontDescriptorCopyAttribute($0, kCTFontFamilyNameAttribute) as? String
        }
        DispatchQueue.main.async { result(names) }
      }
    }
  #endif

  /// Every style of `family` with what is in its file.
  private static func styles(of family: String) -> [[String: FlutterStandardTypedData]] {
    let same = NSSet(object: kCTFontFamilyNameAttribute) as CFSet
    let found = CTFontDescriptorCreateMatchingFontDescriptors(descriptor(family), same)
    var left = limit
    var fonts: [[String: FlutterStandardTypedData]] = []
    for style in found as? [CTFontDescriptor] ?? [] {
      let font = CTFontCreateWithFontDescriptor(style, 0, nil)
      let name = CTFontCopyFamilyName(font) as String
      // Without a match there is a substitute.
      guard name.caseInsensitiveCompare(family) == .orderedSame else { continue }
      guard let content = tables(in: font, &left) else { return [] }
      fonts.append(content)
      // All styles of a variable font are in the same file.
      if content["fvar"] != nil { return [content] }
    }
    return fonts
  }

  private static func tables(
    in font: CTFont, _ left: inout Int
  ) -> [String: FlutterStandardTypedData]? {
    guard let tags = CTFontCopyAvailableTables(font, []) else { return [:] }
    var content: [String: FlutterStandardTypedData] = [:]
    for index in 0..<CFArrayGetCount(tags) {
      // The array contains the numbers themselves, not objects.
      let tag = CTFontTableTag(truncatingIfNeeded: UInt(bitPattern: CFArrayGetValueAtIndex(tags, index)))
      guard let table = CTFontCopyTable(font, tag, []) as Data? else { continue }
      left -= table.count
      if left < 0 { return nil }
      let name = withUnsafeBytes(of: tag.bigEndian) { String(decoding: $0, as: UTF8.self) }
      content[name] = FlutterStandardTypedData(bytes: table)
    }
    return content
  }
}
