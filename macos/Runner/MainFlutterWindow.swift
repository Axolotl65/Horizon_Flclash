import Cocoa
import FlutterMacOS
import Network

class MainFlutterWindow: NSWindow {
    private var hiddenAtLaunch = false
    private let cfPath = NWPathMonitor()
    private var cfPathEpoch = 0

    override func awakeFromNib() {
        let flutterViewController = FlutterViewController()
        let windowFrame = self.frame
        self.contentViewController = flutterViewController
        self.setFrame(windowFrame, display: true)
        
        RegisterGeneratedPlugins(registry: flutterViewController)
        let channel = FlutterMethodChannel(
            name: "fl_clash/cf_path", binaryMessenger: flutterViewController.engine.binaryMessenger
        )
        cfPath.pathUpdateHandler = { [weak self] _ in
            guard let self = self else { return }
            self.cfPathEpoch += 1
            if self.cfPathEpoch > 1 { channel.invokeMethod("changed", arguments: nil) }
        }
        cfPath.start(queue: .main)
        channel.setMethodCallHandler { [weak self] call, result in
            guard call.method == "cost" else { result(FlutterMethodNotImplemented); return }
            guard let self = self, self.cfPathEpoch > 0 else { result(nil); return }
            let path = self.cfPath.currentPath
            let known = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            result(["epoch": self.cfPathEpoch, "unmetered": known && path.status == .satisfied
                && !path.isExpensive && !path.isConstrained && !path.usesInterfaceType(.cellular)])
        }
        super.awakeFromNib()
    }
    override public func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        super.order(place, relativeTo: otherWin)
        // Only the first order hides the window, which Dart shows once it is configured.
        if !hiddenAtLaunch {
            hiddenAtLaunch = true
            setIsVisible(false)
        }
    }
}
