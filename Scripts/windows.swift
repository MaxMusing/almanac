// Lists on-screen windows for an app so they can be captured with `screencapture -l <id>`.
// Usage: swift Scripts/windows.swift [owner-name-substring]
import CoreGraphics
import Foundation

let filter = CommandLine.arguments.dropFirst().first?.lowercased()
let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
let list = (CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]) ?? []
for w in list {
    let owner = w[kCGWindowOwnerName as String] as? String ?? ""
    if let filter, !owner.lowercased().contains(filter) { continue }
    let layer = w[kCGWindowLayer as String] as? Int ?? 0
    guard layer == 0 else { continue }
    let id = w[kCGWindowNumber as String] as? Int ?? 0
    let name = w[kCGWindowName as String] as? String ?? ""
    let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
    print("\(id)\t\(owner)\t\(Int(b["Width"] ?? 0))x\(Int(b["Height"] ?? 0))\t\(name)")
}
