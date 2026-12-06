import UIKit
import WebKit

/// 许愿墙网页版底部弹窗：App 自己的系统 sheet 内嵌 WKWebView。
/// 2026-12-06 Li 定：替代全屏 SFSafariViewController，网页嵌进底部卡片、可下滑关闭。
/// 网页匿名、不走 Plus 门；只看 wishwall 远程开关（调用方在 present 前兜底）。
/// 注意：WKWebView 与 SFSafariViewController 各用一份网站数据，匿名设备 id
/// 不互通——从 Safari 版切过来后，匿名票按新设备 id 重新计（旧票仍在库里）。
final class BearyWishWallSheetViewController: UIViewController, BearySystemSheetSizing {

    /// 高 sheet：许愿墙是整页内容，内容高取屏幕高 88%（与系统 sheet detent 封顶同值）。
    private static let sheetHeightRatio: CGFloat = 0.88

    private let url: URL

    private lazy var webView: WKWebView = {
        let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.backgroundColor = BearyColors.surface3
        webView.isOpaque = false
        return webView
    }()

    init(url: URL) {
        self.url = url
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.surface3
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySystemSheet.contentBottomPadding),
        ])
        webView.load(URLRequest(url: url))
    }

    /// 按当前宽度算内容高，推给系统 sheet 当 detent 高。
    /// extraBottomInset 只在进场前（未进窗口、安全区为 0）用调用方的安全区补齐。
    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        let width = view.bounds.width > 0 ? view.bounds.width : bearyFallbackWidth(for: view)
        let height = UIScreen.main.bounds.height * Self.sheetHeightRatio + extraBottomInset
        let preferred = CGSize(width: width, height: height)
        if preferredContentSize != preferred {
            preferredContentSize = preferred
            BearySystemSheet.refreshDetentsIfNeeded(for: self)
        }
    }
}
