import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController

    RegisterGeneratedPlugins(registry: flutterViewController)

    let arguments = ProcessInfo.processInfo.arguments
    let titleIndex = arguments.firstIndex(of: "--title")
    if let titleIndex, arguments.indices.contains(titleIndex + 1) {
      self.title = arguments[titleIndex + 1]
    } else {
      self.title = "PeachTalk"
    }

    let isChatWindow = arguments.contains("--chat") || arguments.contains("--temp-student") || arguments.contains("--group")
    let windowSize = NSSize(width: 460, height: isChatWindow ? 760 : 820)
    self.minSize = NSSize(width: 380, height: 560)

    if let visibleFrame = (self.screen ?? NSScreen.main)?.visibleFrame {
      let cascadeStep = isChatWindow
        ? CGFloat(ProcessInfo.processInfo.processIdentifier % 5) * 18
        : 0
      let centeredX = visibleFrame.midX - windowSize.width / 2
      let centeredY = visibleFrame.midY - windowSize.height / 2
      let origin = NSPoint(
        x: min(max(centeredX + cascadeStep, visibleFrame.minX), visibleFrame.maxX - windowSize.width),
        y: min(max(centeredY - cascadeStep, visibleFrame.minY), visibleFrame.maxY - windowSize.height)
      )
      self.setFrame(NSRect(origin: origin, size: windowSize), display: true)
    } else {
      self.setContentSize(windowSize)
      self.center()
    }

    super.awakeFromNib()
  }
}
