import Cocoa
import FlutterMacOS
import Network

class MainFlutterWindow: NSWindow {
    private var hiddenAtLaunch = false
    private let cfPath = NWPathMonitor()
    private var cfPathEpoch = 0
    private var cfInterfaces: [Int]?
    private var cfLastUplink: [Int]?

    override func awakeFromNib() {
        let flutterViewController = FlutterViewController()
        let windowFrame = self.frame
        self.contentViewController = flutterViewController
        self.setFrame(windowFrame, display: true)
        
        RegisterGeneratedPlugins(registry: flutterViewController)
        let channel = FlutterMethodChannel(
            name: "fl_clash/cf_path", binaryMessenger: flutterViewController.engine.binaryMessenger
        )
        cfPath.pathUpdateHandler = { [weak self] path in
            guard let self = self else { return }
            // Tunnel and DNS updates can notify us without changing the uplink.
            let interfaces = path.availableInterfaces.filter {
                ($0.type == .wifi || $0.type == .wiredEthernet || $0.type == .cellular)
                    && path.usesInterfaceType($0.type)
            }.map { $0.index }.sorted()
            if path.status == .satisfied && interfaces.isEmpty && self.cfInterfaces != nil {
                return // A tunnel-only view does not identify a new physical path.
            }
            let active = path.status == .satisfied ? interfaces : []
            guard active != self.cfInterfaces else { return }
            self.cfInterfaces = active
            self.cfPathEpoch += 1
            let restored = path.usesInterfaceType(.wifi) ? "restoredWifi" : "restored"
            let change = active.isEmpty ? "offline" :
                (active == self.cfLastUplink ? restored : "switched")
            if !active.isEmpty { self.cfLastUplink = active }
            if self.cfPathEpoch > 1 { channel.invokeMethod("changed", arguments: change) }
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
