import Combine
import Foundation
#if canImport(UIKit)
import UIKit
#endif

enum DelightPopupCloseButtonAction {
    case minimize
    case dismiss
}

enum DelightPopupState {
    case idle
    case loading
    case ready(DelightConfigDTO, DelightPopupTheme, String?)
    case hidden
    case failed(String)
}

@MainActor
final class DelightPopupController: ObservableObject {
    static let shared = DelightPopupController()

    @Published var isPresented = false
    @Published var isMinimized = false
    @Published var closeButtonShowsDismiss = false
    @Published var state: DelightPopupState = .idle
    @Published var payload: DelightRequestPayload?
    @Published var callbacks: DelightCallbacks = .init()
    @Published var config: DelightConfigDTO?
    @Published var consentGranted = true
    /// Survives minimize/reopen because the overlay view (and its `@State`) is destroyed.
    @Published var carouselRewardIndex = 0
    @Published var claimedRewardIds = Set<String>()

    private var currentRewardId: String?
    private var didClickCurrentReward = false
    private var didRecordIgnoreForCurrentPresentation = false
    private var didCommitVisibleImpression = false
    private var impressedRewardIdsThisPresentation = Set<String>()
    private(set) var initializedBrandName: String?
    private var presentationEpoch = 0
    private var lifecycleCancellables = Set<AnyCancellable>()
    private var didInstallApplicationLifecycleObservers = false
    private var configLoadInProgress = false
    private var configLoadTargetBrand: String?
    private var configLoadToken = 0

    private init() {
        installApplicationLifecycleObserversIfNeeded()
    }

#if canImport(UIKit)
    private func installApplicationLifecycleObserversIfNeeded() {
        guard !didInstallApplicationLifecycleObservers else { return }
        didInstallApplicationLifecycleObservers = true

        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.handleEnterBackgroundForLifecycle()
            }
            .store(in: &lifecycleCancellables)

        NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.handleEnterForegroundForLifecycle()
            }
            .store(in: &lifecycleCancellables)
    }
#else
    private func installApplicationLifecycleObserversIfNeeded() {}
#endif

    func show(payload: DelightRequestPayload, callbacks: DelightCallbacks) {
        guard !DelightSessionGuard.shouldNoOpPublicAPI else { return }

        presentationEpoch &+= 1
        let epoch = presentationEpoch

        self.payload = payload
        self.callbacks = callbacks
        hideMinimizedBadgeOverlay()
        hidePopupOverlay()
        isMinimized = false
        closeButtonShowsDismiss = false
        if DelightPopupSessionStore.areRewardsExhausted(
            orderId: payload.orderId,
            brandName: initializedBrandName
        ) {
            isPresented = false
            state = .hidden
            return
        }
        guard consentGranted else {
            abandonPresentationSilently()
            return
        }
        self.state = .loading
        resetPresentationTracking()
        Task { await self.fetchConfigAndBuildPopup(expectedEpoch: epoch) }
    }

    func show() {
        isPresented = true
        if case .ready = state {
            return
        }
        state = .idle
    }

    func dismissSafely() {
        presentationEpoch &+= 1
        DelightFailSafe.run {
            performDismiss()
        } onFailure: { error in
            DelightFailSafeLog.sdkError("Dismiss failed: \(error.localizedDescription)")
            self.abandonPresentationSilently()
        }
    }

    private func performDismiss() {
        recordIgnoreIfNoClick()
        hidePopupOverlay()
        hideMinimizedBadgeOverlay()
        isMinimized = false
        closeButtonShowsDismiss = false
        isPresented = false
        state = .hidden
        DelightPopupSessionStore.clear()
        let dismissCallback = callbacks.onDismiss
        resetPresentationTracking()
        DelightHostCallbacks.invokeDismiss(dismissCallback)
    }

    func dismiss() {
        dismissSafely()
    }

    func abandonPresentationSilently() {
        presentationEpoch &+= 1
        hidePopupOverlay()
        hideMinimizedBadgeOverlay()
        isMinimized = false
        closeButtonShowsDismiss = false
        isPresented = false
        state = .hidden
        DelightPopupSessionStore.clear()
        resetPresentationTracking()
    }

    func tearDownAfterRenderFailure() {
        DelightFailSafeLog.sdkError("Render path failed; tearing down popup")
        abandonPresentationSilently()
    }

    /// Claim or No thanks has been used on every reward. Hide the popup and the present icon.
    func completeAllRewards() {
        DelightPopupSessionStore.markRewardsExhausted(
            orderId: payload?.orderId ?? "",
            brandName: initializedBrandName ?? ""
        )
        hidePopupOverlay()
        hideMinimizedBadgeOverlay()
        isMinimized = false
        closeButtonShowsDismiss = false
        isPresented = false
        state = .hidden
        DelightPopupSessionStore.clear()
        let dismissCallback = callbacks.onDismiss
        resetPresentationTracking()
        DelightHostCallbacks.invokeDismiss(dismissCallback)
    }

    /// Collapses the popup to a present icon without recording an ignore.
    /// GWR can do this again after every reopen. Stagecoach still switches to X on reopen.
    func minimize() {
        guard case .ready(let config, _, _) = state, config.isPresentIconEnabled else { return }
        let rewardId = visibleRewardId(in: config)
        hidePopupOverlay()
        isMinimized = true
        isPresented = false
        if config.isGWRBrand {
            closeButtonShowsDismiss = false
            DelightHostCallbacks.invokeOverlayMinimised(callbacks.onOverlayMinimised, rewardId: rewardId ?? "")
        }
        showMinimizedPresentIcon()
        persistSessionSnapshot()
    }

    /// Reopens the reward popup from the present icon.
    /// Stagecoach then shows X. GWR keeps minimise so the customer can minimise again.
    func expandFromMinimized() {
        guard case .ready(let config, _, _) = state, config.isPresentIconEnabled else { return }
        let rewardId = visibleRewardId(in: config)
        if config.isGWRBrand {
            DelightHostCallbacks.invokeGiftIconTapped(callbacks.onGiftIconTapped, rewardId: rewardId ?? "")
        }
        hideMinimizedBadgeOverlay()
        closeButtonShowsDismiss = !config.isGWRBrand
        isMinimized = false
        isPresented = true
        showPopupOverlay()
        persistSessionSnapshot()
    }

    /// GWR: the customer left the page that owns the gift icon. The icon does not return for this booking.
    func retirePresentIconForPageLeave() {
        guard isMinimized, isCurrentPresentationGwr else { return }
#if canImport(UIKit)
        DelightPageScopedPresentIcon.hide(intentional: true)
        DelightMinimizedBadgeOverlay.hide()
#endif
        isMinimized = false
        isPresented = false
        DelightPopupSessionStore.clear()
    }

    private func visibleRewardId(in config: DelightConfigDTO) -> String? {
        let rewards = config.resolvedRewards
        if !rewards.isEmpty {
            let index = min(max(carouselRewardIndex, 0), rewards.count - 1)
            if let id = rewards[index].id, !id.isEmpty {
                return id
            }
        }
        return currentRewardId
    }

    func markRewardBecameVisible(at index: Int, in config: DelightConfigDTO) {
        let rewards = config.resolvedRewards
        guard !rewards.isEmpty else { return }
        let clampedIndex = min(max(index, 0), rewards.count - 1)
        markRewardBecameVisible(rewards[clampedIndex].id)
    }

    func markRewardBecameVisible(_ rewardId: String?) {
        guard let rewardId, !rewardId.isEmpty else { return }
        guard !impressedRewardIdsThisPresentation.contains(rewardId) else { return }

        impressedRewardIdsThisPresentation.insert(rewardId)
        currentRewardId = rewardId
        commitVisibleImpressionIfNeeded(at: Date())
        triggerBackendImpressionTracking(rewardId: rewardId)
        DelightHostCallbacks.invokeImpression(callbacks.onImpression, rewardId: rewardId)
    }

    func markDismissedByCloseButton() {
        recordIgnoreIfNoClick()
    }

    func markRewardClicked(_ rewardId: String?) {
        didClickCurrentReward = true
        if let payload {
            DelightRewardSelectionService.recordClick(payload: payload, rewardId: rewardId)
        }
        triggerBackendRewardClaimTracking(rewardId: rewardId)
    }

    func clearInitializationError() {}

    func setInitializedBrandName(_ value: String?) {
        initializedBrandName = value
    }

    func beginConfigLoad(for brandName: String) -> Int {
        configLoadInProgress = true
        configLoadTargetBrand = brandName
        return configLoadToken
    }

    func endConfigLoad() {
        configLoadInProgress = false
        configLoadTargetBrand = nil
    }

    func shouldApplyConfigLoad(token: Int) -> Bool {
        token == configLoadToken
    }

    func prepareForBrandSwitch() {
        configLoadToken &+= 1
        endConfigLoad()
        dismissSafely()
        config = nil
        clearInitializationError()
        initializedBrandName = nil
        DelightPopupSessionStore.clear()
    }

    func resetForTesting() {
        abandonPresentationSilently()
        config = nil
        payload = nil
        callbacks = .init()
        initializedBrandName = nil
        DelightPopupSessionStore.clear()
        state = .idle
        presentationEpoch = 0
        configLoadToken = 0
        endConfigLoad()
    }

    func persistSessionSnapshot() {
        guard let payload else {
            DelightPopupSessionStore.clear()
            return
        }
        let orderId = payload.orderId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard
            !orderId.isEmpty,
            let brandName = initializedBrandName,
            !brandName.isEmpty
        else {
            DelightPopupSessionStore.clear()
            return
        }

        guard case .ready(let config, _, _) = state else {
            if isMinimized {
                DelightPopupSessionStore.save(
                    DelightPopupSessionStore.Snapshot(
                        orderId: orderId,
                        brandName: brandName,
                        carouselRewardIndex: carouselRewardIndex,
                        claimedRewardIds: Array(claimedRewardIds),
                        isMinimized: true,
                        impressedRewardIds: Array(impressedRewardIdsThisPresentation)
                    )
                )
            }
            return
        }

        DelightPopupSessionStore.save(
            DelightPopupSessionStore.Snapshot(
                orderId: orderId,
                brandName: brandName,
                carouselRewardIndex: carouselRewardIndex,
                claimedRewardIds: Array(claimedRewardIds),
                isMinimized: isMinimized,
                impressedRewardIds: Array(impressedRewardIdsThisPresentation)
            )
        )
        _ = config
    }

    @discardableResult
    func restoreSessionSnapshotIfMatching(orderId: String?, brandName: String?) -> Bool {
        guard
            let snapshot = DelightPopupSessionStore.load(),
            let orderId = orderId?.trimmingCharacters(in: .whitespacesAndNewlines),
            !orderId.isEmpty,
            orderId == snapshot.orderId,
            brandName == snapshot.brandName
        else {
            return false
        }

        carouselRewardIndex = snapshot.carouselRewardIndex
        claimedRewardIds = Set(snapshot.claimedRewardIds)
        impressedRewardIdsThisPresentation = Set(snapshot.impressedRewardIds)
        isMinimized = snapshot.isMinimized
        if config?.isGWRBrand == true {
            closeButtonShowsDismiss = !(config?.isPresentIconEnabled ?? true)
        } else {
            closeButtonShowsDismiss = snapshot.isMinimized || !(config?.isPresentIconEnabled ?? true)
        }
        return true
    }

    func handleEnterBackgroundForLifecycle() {
        persistSessionSnapshot()
    }

    func handleEnterForegroundForLifecycle() {
        guard case .ready = state else { return }
        if isMinimized {
            showMinimizedPresentIcon()
        } else if isPresented {
            showPopupOverlay()
        }
    }

    func handleInterfaceRotationForLifecycle() {
        guard case .ready = state else { return }
        persistSessionSnapshot()
        if isPresented {
            showPopupOverlay()
        } else if isMinimized {
            showMinimizedPresentIcon()
        }
    }

    func buildPopupFromCurrentConfig() async {
        presentationEpoch &+= 1
        let epoch = presentationEpoch
        await fetchConfigAndBuildPopup(expectedEpoch: epoch)
    }

    func isConfigLoaded(for brandName: String) -> Bool {
        config != nil && initializedBrandName == brandName
    }

    func setConsent(granted: Bool) {
        consentGranted = granted
        if !granted {
            dismiss()
            payload = nil
        }
    }

    private func fetchConfigAndBuildPopup(expectedEpoch: Int) async {
        guard expectedEpoch == presentationEpoch else { return }
        guard !DelightSessionGuard.shouldNoOpPublicAPI else {
            abandonPresentationSilently()
            return
        }

        await DelightFailSafe.runAsync {
            try await self.buildPopupIfStillCurrent(expectedEpoch: expectedEpoch)
        } onFailure: { error in
            DelightFailSafeLog.sdkError("Popup build failed: \(error.localizedDescription)")
            self.abandonPresentationSilently()
        }
    }

    private func buildPopupIfStillCurrent(expectedEpoch: Int) async throws {
        guard expectedEpoch == presentationEpoch else { return }
        guard let payload else {
            abandonPresentationSilently()
            return
        }

        if DelightPopupSessionStore.areRewardsExhausted(
            orderId: payload.orderId,
            brandName: initializedBrandName
        ) {
            hidePopupOverlay()
            hideMinimizedBadgeOverlay()
            isMinimized = false
            isPresented = false
            state = .hidden
            return
        }

        guard let resolvedConfig = config else {
            if configLoadInProgress {
                DelightFailSafeLog.debug("Popup show skipped: config load in progress")
            } else {
                DelightFailSafeLog.debug("Popup show skipped: SDK not initialized for a brand")
            }
            abandonPresentationSilently()
            return
        }

        if configLoadInProgress {
            abandonPresentationSilently()
            return
        }

        guard expectedEpoch == presentationEpoch else { return }

        switch DelightConfigValidator.validateForPresentation(resolvedConfig) {
        case .success:
            break
        case .failure(let reason):
            DelightFailSafeLog.debug("Config not presentable: \(reason)")
            abandonPresentationSilently()
            return
        }

        guard let selectedConfig = DelightRewardSelectionService.selectConfig(
            from: resolvedConfig,
            payload: payload
        ) else {
            abandonPresentationSilently()
            return
        }

        switch DelightConfigValidator.validateForPresentation(selectedConfig) {
        case .success:
            break
        case .failure:
            abandonPresentationSilently()
            return
        }

        guard expectedEpoch == presentationEpoch else { return }

        let selectedRewardId = selectedConfig.popup?.rewards?.first?.id
        let theme = DelightPopupTheme.fromBrandTheme(selectedConfig.popup?.theme)
        state = .ready(selectedConfig, theme, selectedRewardId)
        currentRewardId = selectedRewardId
        didClickCurrentReward = false
        closeButtonShowsDismiss = !selectedConfig.isPresentIconEnabled
        isMinimized = false
        isPresented = true

        if restoreSessionSnapshotIfMatching(
            orderId: payload.orderId,
            brandName: initializedBrandName
        ), isMinimized {
            isPresented = false
            showMinimizedPresentIcon()
            persistSessionSnapshot()
            return
        }

        showPopupOverlay()
        persistSessionSnapshot()
    }

    func closeButtonAction(for config: DelightConfigDTO) -> DelightPopupCloseButtonAction {
        guard config.isPresentIconEnabled else { return .dismiss }
        return closeButtonShowsDismiss ? .dismiss : .minimize
    }

    func shouldMinimizeOnCloseTap(for config: DelightConfigDTO) -> Bool {
        config.isPresentIconEnabled && !closeButtonShowsDismiss
    }

    private func commitVisibleImpressionIfNeeded(at date: Date) {
        guard
            !didCommitVisibleImpression,
            let payload,
            let rewardId = currentRewardId,
            !rewardId.isEmpty
        else { return }
        didCommitVisibleImpression = true
        DelightRewardSelectionService.recordVisibleImpression(
            payload: payload,
            rewardId: rewardId,
            at: date,
            suppressionRules: config?.suppressionRules
        )
    }

    private func recordIgnoreIfNoClick() {
        guard
            !didRecordIgnoreForCurrentPresentation,
            let payload,
            let rewardId = currentRewardId,
            !rewardId.isEmpty,
            !didClickCurrentReward
        else { return }

        didRecordIgnoreForCurrentPresentation = true
        DelightRewardSelectionService.recordIgnore(
            payload: payload,
            rewardId: rewardId,
            at: Date()
        )
    }

    private func resetPresentationTracking() {
        currentRewardId = nil
        didClickCurrentReward = false
        didRecordIgnoreForCurrentPresentation = false
        didCommitVisibleImpression = false
        impressedRewardIdsThisPresentation = []
        carouselRewardIndex = 0
        claimedRewardIds = []
    }

    private func showPopupOverlay() {
#if canImport(UIKit)
        DelightPopupOverlay.show()
#endif
    }

    private func hidePopupOverlay() {
#if canImport(UIKit)
        DelightPopupOverlay.hide()
#endif
    }

    private func minimizedBadgeTheme() -> DelightPopupTheme {
        if case .ready(_, let theme, _) = state {
            return theme
        }
        return DelightPopupTheme.fromBrandTheme(config?.popup?.theme)
    }

    private var isCurrentPresentationGwr: Bool {
        if case .ready(let config, _, _) = state {
            return config.isGWRBrand
        }
        return config?.isGWRBrand ?? false
    }

    private func showMinimizedPresentIcon() {
        if isCurrentPresentationGwr {
            showPageScopedPresentIcon()
        } else {
            showMinimizedBadgeOverlay()
        }
    }

    private func showPageScopedPresentIcon() {
#if canImport(UIKit)
        guard isPresentIconEnabledForCurrentPresentation else { return }
        DelightPageScopedPresentIcon.show(theme: minimizedBadgeTheme(), onTap: { [weak self] in
            self?.expandFromMinimized()
        }, onPageLeft: { [weak self] in
            self?.retirePresentIconForPageLeave()
        })
#endif
    }

    private func showMinimizedBadgeOverlay() {
#if canImport(UIKit)
        guard isPresentIconEnabledForCurrentPresentation else { return }
        DelightMinimizedBadgeOverlay.show(theme: minimizedBadgeTheme()) { [weak self] in
            self?.expandFromMinimized()
        }
#endif
    }

    private var isPresentIconEnabledForCurrentPresentation: Bool {
        if case .ready(let config, _, _) = state {
            return config.isPresentIconEnabled
        }
        return config?.isPresentIconEnabled ?? true
    }

    private func hideMinimizedBadgeOverlay() {
#if canImport(UIKit)
        DelightMinimizedBadgeOverlay.hide()
        DelightPageScopedPresentIcon.hide(intentional: true)
#endif
    }

    private func triggerBackendImpressionTracking(rewardId: String) {
        guard
            consentGranted,
            let config,
            let partnerId = config.partnerId, !partnerId.isEmpty,
            !rewardId.isEmpty
        else { return }

        let request = DelightTrackingService.RewardImpressionRequest(
            hostPartnerId: partnerId,
            rewardId: rewardId,
            impressionCount: 1
        )

        let apiUrl = config.apiUrl
        Task.detached {
            do {
                try await DelightTrackingService.trackRewardImpression(
                    request: request,
                    apiBaseURLString: apiUrl,
                    partnerIdHeader: partnerId
                )
            } catch {
                let message = "Failed to track reward impression: \(error.localizedDescription)"
                DelightFailSafeLog.debug(message)
            }
        }
    }

    private func triggerBackendRewardClaimTracking(rewardId: String?) {
        guard
            consentGranted,
            let config,
            let partnerId = config.partnerId, !partnerId.isEmpty,
            let brandName = initializedBrandName, !brandName.isEmpty,
            let rewardId, !rewardId.isEmpty,
            let payload
        else { return }

        let suppliedOrderId = payload.orderId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let orderId: String
        if !suppliedOrderId.isEmpty {
            orderId = suppliedOrderId
        } else if Self.isStagecoachBrand(brandName) {
            orderId = makeFallbackOrderId(brandName: brandName)
        } else {
            return
        }

        let request = DelightTrackingService.RewardClaimRequest(
            partnerId: partnerId,
            brandName: brandName,
            customerEmail: payload.email ?? "",
            orderReward: rewardId,
            orderId: orderId
        )

        let apiUrl = config.apiUrl
        Task { [weak self] in
            guard let self else { return }
            await self.runWithBackgroundExecution {
                do {
                    try await DelightTrackingService.trackRewardClaim(
                        request: request,
                        apiBaseURLString: apiUrl,
                        partnerIdHeader: partnerId
                    )
                } catch {
                    let message = "Failed to track reward claim: \(error.localizedDescription)"
                    DelightFailSafeLog.debug(message)
                }
            }
        }
    }

    private func runWithBackgroundExecution(
        operation: @escaping @Sendable () async -> Void
    ) async {
#if canImport(UIKit)
        let taskName = "DelightRewardClaimTracking-\(UUID().uuidString)"
        var taskId = UIBackgroundTaskIdentifier.invalid
        var operationTask: Task<Void, Never>?

        taskId = UIApplication.shared.beginBackgroundTask(withName: taskName) {
            operationTask?.cancel()
            if taskId != .invalid {
                UIApplication.shared.endBackgroundTask(taskId)
                taskId = .invalid
            }
        }

        operationTask = Task {
            await operation()
        }
        await operationTask?.value

        if taskId != .invalid {
            UIApplication.shared.endBackgroundTask(taskId)
            taskId = .invalid
        }
#else
        await operation()
#endif
    }

    /// `stagecoachbus-com`, `stagecoach.co.uk`, and the same names as config URLs.
    static func isStagecoachBrand(_ brandName: String?) -> Bool {
        let raw = (brandName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return false }
        let source: String
        if raw.lowercased().hasPrefix("http://") || raw.lowercased().hasPrefix("https://") {
            source = raw.split(separator: "/").last.map(String.init) ?? raw
        } else {
            source = raw
        }
        var slug = source
            .split(separator: "/").first.map(String.init) ?? source
        slug = slug.split(separator: "?").first.map(String.init) ?? slug
        slug = slug.split(separator: "#").first.map(String.init) ?? slug
        slug = slug.replacingOccurrences(of: ".json", with: "")
        slug = slug.lowercased()
        if slug.hasPrefix("www.") {
            slug.removeFirst(4)
        }
        slug = slug.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        slug = slug
            .replacingOccurrences(of: ".", with: "_")
            .replacingOccurrences(of: "-", with: "_")
        return slug.hasPrefix("stagecoach")
    }

    /// 1.0.11 claim id when Stagecoach omits the purchase reference.
    private func makeFallbackOrderId(brandName: String) -> String {
        let brandPrefix = brandName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "-")
        let timestampMs = Int(Date().timeIntervalSince1970 * 1000)
        return "\(brandPrefix)-\(timestampMs)"
    }
}
