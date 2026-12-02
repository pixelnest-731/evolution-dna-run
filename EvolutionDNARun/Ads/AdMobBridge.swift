import UIKit
import GoogleMobileAds
import UserMessagingPlatform

/// Google Mobile Ads SDK（v12+）の薄いラッパー。広告ユニットIDは AdMob「Evolution DNA Run」アプリのもの。
@MainActor
final class AdMobBridge: NSObject, FullScreenContentDelegate {
    static let shared = AdMobBridge()
    private let interstitialID = "ca-app-pub-6449351144069698/1267518932"
    private let rewardedID = "ca-app-pub-6449351144069698/4774364155"
    private var interstitial: InterstitialAd?
    private var rewarded: RewardedAd?
    private var onDismiss: (() -> Void)?
    private var started = false
    private var retryDelay: TimeInterval = 30

    /// 起動時に呼ぶ。同意（EEA等）を確認してからSDKを開始する。
    func start() {
        ConsentInformation.shared.requestConsentInfoUpdate(with: RequestParameters()) { [weak self] _ in
            Task { @MainActor in
                try? await ConsentForm.loadAndPresentIfRequired(from: nil)
                self?.startIfAllowed()
            }
        }
        startIfAllowed()
    }
    private func startIfAllowed() {
        guard ConsentInformation.shared.canRequestAds, !started else { return }
        started = true
        MobileAds.shared.start()
        loadInterstitial(); loadRewarded()
    }
    private func loadInterstitial() {
        InterstitialAd.load(with: interstitialID, request: Request()) { [weak self] ad, _ in
            Task { @MainActor in
                guard let self else { return }
                self.interstitial = ad; ad?.fullScreenContentDelegate = self
                if ad == nil { self.retry { $0.loadInterstitial() } }
            }
        }
    }
    private var loadingRewarded = false
    private func loadRewarded() {
        guard !loadingRewarded, rewarded == nil else { return }
        loadingRewarded = true
        RewardedAd.load(with: rewardedID, request: Request()) { [weak self] ad, _ in
            Task { @MainActor in
                guard let self else { return }
                self.loadingRewarded = false
                self.rewarded = ad; ad?.fullScreenContentDelegate = self
                if ad == nil { self.retry { $0.loadRewarded() } } else { self.retryDelay = 30 }
            }
        }
    }
    private func retry(_ load: @escaping (AdMobBridge) -> Void) {
        let d = retryDelay; retryDelay = min(retryDelay * 2, 300)
        DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak self] in if let self { load(self) } }
    }
    private var root: UIViewController? {
        var vc = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
        while let p = vc?.presentedViewController, !p.isBeingDismissed { vc = p }
        return vc
    }
    /// 広告が用意できていなければそのまま続行。
    func showInterstitial(_ done: @escaping () -> Void) {
        guard let ad = interstitial, let root else { done(); loadInterstitial(); return }
        interstitial = nil
        onDismiss = { [weak self] in done(); self?.loadInterstitial() }
        ad.present(from: root)
    }
    /// 報酬は広告を最後まで見たときだけ付与する。未準備なら最大8秒読み込みを待ち、それでも無理なら付与せず案内を出す。
    func showRewarded(_ done: @escaping (Bool) -> Void) {
        if let ad = rewarded, let root { present(ad, from: root, done); return }
        if !started { startIfAllowed() }
        loadRewarded()
        waitForRewarded(remaining: 16, done)
    }
    private func waitForRewarded(remaining: Int, _ done: @escaping (Bool) -> Void) {
        if let ad = rewarded, let root { present(ad, from: root, done); return }
        guard remaining > 0 else { done(false); showUnavailable(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { done(false); return }
            self.waitForRewarded(remaining: remaining - 1, done)
        }
    }
    private func present(_ ad: RewardedAd, from root: UIViewController, _ done: @escaping (Bool) -> Void) {
        rewarded = nil
        var earned = false
        onDismiss = { [weak self] in done(earned); self?.loadRewarded() }
        ad.present(from: root) { earned = true }
    }
    private func showUnavailable() {
        guard let root else { return }
        let a = UIAlertController(title: "広告を読み込めませんでした", message: "通信状況を確認して、少し時間をおいてからもう一度お試しください。", preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default))
        root.present(a, animated: true)
    }
    nonisolated func adDidDismissFullScreenContent(_ ad: FullScreenPresentingAd) {
        Task { @MainActor in self.onDismiss?(); self.onDismiss = nil }
    }
    nonisolated func ad(_ ad: FullScreenPresentingAd, didFailToPresentFullScreenContentWithError error: Error) {
        Task { @MainActor in self.onDismiss?(); self.onDismiss = nil }
    }
}
