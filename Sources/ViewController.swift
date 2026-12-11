import UIKit
import WebKit

class ViewController: UIViewController, WKNavigationDelegate {
    private var webView: WKWebView!
    private let bundledBuild = 225
    private let otaBase = "http://138.16.191.232:8080"

    override var prefersStatusBarHidden: Bool { return true }
    override var prefersHomeIndicatorAutoHidden: Bool { return true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { return .all }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { return .landscape }
    override var shouldAutorotate: Bool { return true }

    private func otaFileURL() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("ota", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("index.html")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 7/255, green: 10/255, blue: 15/255, alpha: 1)

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .default()

        webView = WKWebView(frame: .zero, configuration: config)
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = view.backgroundColor
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.automaticallyAdjustsScrollIndicatorInsets = false
        webView.allowsBackForwardNavigationGestures = false
        view.addSubview(webView)

        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])

        let savedBuild = UserDefaults.standard.integer(forKey: "rfu_ota_build")
        let otaURL = otaFileURL()
        if savedBuild > bundledBuild && FileManager.default.fileExists(atPath: otaURL.path) {
            LocalWebServer.shared.setOtaIndexURL(otaURL)
        } else {
            LocalWebServer.shared.setOtaIndexURL(nil)
        }

        if let wwwDir = Bundle.main.resourceURL?.appendingPathComponent("www") {
            LocalWebServer.shared.start(rootURL: wwwDir) { [weak self] port in
                guard let self = self else { return }
                let activeBuild = max(self.bundledBuild, savedBuild)
                guard let url = URL(string: "http://127.0.0.1:\(port)/index.html?b=\(activeBuild)") else { return }
                self.webView.load(URLRequest(url: url))
                self.checkOtaUpdate(port: port)
            }
        }
    }

    private func checkOtaUpdate(port: UInt16) {
        guard let verURL = URL(string: "\(otaBase)/version.json?t=\(Int(Date().timeIntervalSince1970))") else { return }
        var req = URLRequest(url: verURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30.0)
        URLSession.shared.dataTask(with: req) { [weak self] data, resp, _ in
            guard let self = self, let data = data,
                  let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let remoteBuild = obj["build"] as? Int else { return }
            let curBuild = max(self.bundledBuild, UserDefaults.standard.integer(forKey: "rfu_ota_build"))
            guard remoteBuild > curBuild,
                  let htmlURL = URL(string: "\(self.otaBase)/index.html?b=\(remoteBuild)") else { return }
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 60.0
            cfg.timeoutIntervalForResource = 180.0
            let htmlReq = URLRequest(url: htmlURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120.0)
            URLSession(configuration: cfg).dataTask(with: htmlReq) { hData, hResp, _ in
                guard let hData = hData,
                      let hHttp = hResp as? HTTPURLResponse, hHttp.statusCode == 200,
                      hData.count > 50000,
                      let text = String(data: hData, encoding: .utf8),
                      text.contains("Red Front") else { return }
                let dest = self.otaFileURL()
                try? hData.write(to: dest)
                UserDefaults.standard.set(remoteBuild, forKey: "rfu_ota_build")
                LocalWebServer.shared.setOtaIndexURL(dest)
                DispatchQueue.main.async {
                    if let url = URL(string: "http://127.0.0.1:\(port)/index.html?b=\(remoteBuild)") {
                        self.webView.load(URLRequest(url: url))
                    }
                }
            }.resume()
        }.resume()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        webView.frame = view.bounds
    }
}
