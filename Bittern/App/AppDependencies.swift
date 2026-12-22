//
//  AppDependencies.swift
//  Bittern
//
//  The one place that creates network clients and wires them together.
//

import Foundation

struct AppDependencies {
    let credentialsStore: CredentialsStore
    let repository: any PortfolioRepository
    let logoSource: LogoSource
    var networkMonitor: any NetworkMonitor = SystemNetworkMonitor()
    var loadCachedSnapshot: @Sendable () async -> PortfolioSnapshot? = { await PortfolioCache.loadAsync() }
    var saveCachedSnapshot: @Sendable (PortfolioSnapshot) -> Void = { PortfolioCache.save($0) }
    var flushCachedSnapshot: @Sendable () -> Void = { PortfolioCache.flush() }
    var deleteCachedSnapshot: @Sendable () throws -> Void = { try PortfolioCache.clear() }

    static func live() -> AppDependencies {
        #if DEBUG
        if ProcessInfo.processInfo.environment["BITTERN_DEMO"] == "1" {
            return demo()
        }
        #endif

        let session = URLSession.shared
        let currentDate: @Sendable () -> Date = { Date() }
        let serverStore = TradingViewServerStore()
        let logoClient = LogoClient(session: session, serverStore: serverStore)

        let credentialsStore = CredentialsStore()
        #if DEBUG
        DebugSnapTradeCredentialsInjector.injectIfConfigured(into: credentialsStore)
        #endif

        let marketData = TradingViewClient(
            session: session,
            serverStore: serverStore,
            currentDate: currentDate
        )
        if credentialsStore.credentials != nil {
            // The launch is about to ask for prices.
            marketData.connectAhead()
        }

        return AppDependencies(
            credentialsStore: credentialsStore,
            repository: LivePortfolioRepository(
                makeSnapTradeClient: { credentials in
                    SnapTradeClient(credentials: credentials, session: session, currentDate: currentDate)
                },
                marketData: marketData,
                currentDate: currentDate
            ),
            logoSource: .remote(
                LogoImageLoader(
                    cached: { logoClient.cachedImage(for: $0) },
                    warmFromDisk: { await logoClient.warmFromDisk(urls: $0) },
                    image: { name, url in
                        try await logoClient.image(for: name, at: url)
                    }
                )
            )
        )
    }

    #if DEBUG
    /// Made-up data for screenshots: no Keychain, no cache, no network.
    /// `BITTERN_DEMO_STATE` picks a state to show (see `DemoScenario`).
    static func demo() -> AppDependencies {
        let scenario = DemoScenario.current
        let cached = scenario.cachedSnapshot
        return AppDependencies(
            credentialsStore: PreviewSupport.demoCredentialsStore(),
            repository: DemoPortfolioRepository(scenario: scenario),
            logoSource: .none,
            networkMonitor: FixedNetworkMonitor(isOnline: scenario.isOnline),
            loadCachedSnapshot: { cached },
            saveCachedSnapshot: { _ in },
            flushCachedSnapshot: {},
            deleteCachedSnapshot: {}
        )
    }
    #endif
}
