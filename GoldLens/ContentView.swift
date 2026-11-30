import Charts
import ActivityKit
import Combine
import CoreSpotlight
import Foundation
import Security
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import WidgetKit

struct ContentView: View {
    @AppStorage("notificationsEnabled") private var notificationsEnabled = true
    @AppStorage("alertThreshold") private var alertThreshold = 1.5
    @AppStorage("alertCooldownMinutes") private var alertCooldownMinutes = 20
    @AppStorage("alertGold") private var alertGold = true
    @AppStorage("alertDollar") private var alertDollar = true
    @AppStorage("alertEuro") private var alertEuro = false
    @AppStorage("alertSilver") private var alertSilver = false
    @AppStorage("alertRangeBreak") private var alertRangeBreak = false
    @AppStorage("timeSensitiveAlerts") private var timeSensitiveAlerts = false
    @AppStorage("liveActivityEnabled") private var liveActivityEnabled = true
    @AppStorage("marketRefreshMinutes") private var marketRefreshMinutes = 5
    @AppStorage("marketRateMode") private var marketRateMode = MarketRateMode.live.rawValue
    @AppStorage("appLanguage") private var appLanguage = AppLanguage.persian.rawValue
    @StateObject private var marketStore = MarketStore()
    @State private var selectedTab = AppTab.market
    @State private var selectedAsset = MarketAsset.gold
    @State private var showBugReport = false
    private let isRunningInPreview = ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"

    var body: some View {
        TabView(selection: $selectedTab) {
            MarketDashboardView(
                notificationsEnabled: $notificationsEnabled,
                alertThreshold: $alertThreshold,
                alertCooldownMinutes: $alertCooldownMinutes,
                alertGold: $alertGold,
                alertDollar: $alertDollar,
                alertEuro: $alertEuro,
                alertSilver: $alertSilver,
                alertRangeBreak: $alertRangeBreak,
                timeSensitiveAlerts: $timeSensitiveAlerts,
                refreshMinutes: $marketRefreshMinutes,
                rateMode: $marketRateMode,
                liveActivityEnabled: $liveActivityEnabled,
                isRunningInPreview: isRunningInPreview,
                selectedAsset: $selectedAsset,
                marketStore: marketStore
            )
            .tabItem { Label(appText("بازار", "Market"), systemImage: "chart.xyaxis.line") }
            .tag(AppTab.market)

            PortfolioView(marketStore: marketStore)
                .tabItem { Label(appText("دارایی من", "Portfolio"), systemImage: "wallet.pass.fill") }
                .tag(AppTab.portfolio)

            SettingsView(
                notificationsEnabled: $notificationsEnabled,
                alertThreshold: $alertThreshold,
                refreshMinutes: $marketRefreshMinutes,
                rateMode: $marketRateMode,
                liveActivity: $liveActivityEnabled
            )
            .tabItem { Label(appText("تنظیمات", "Settings"), systemImage: "gearshape.fill") }
            .tag(AppTab.settings)
        }
        .tint(.indigo)
        // UIKit's Form caches semantic layout direction. Recreate the tab hierarchy
        // on a language change so English never remains mirrored after Persian.
        .id(appLanguage)
        .environment(\.layoutDirection, language.layoutDirection)
        .environment(\.locale, language.locale)
        .onAppear(perform: handleAppAppearance)
        .onChange(of: appLanguage) { _, _ in
            marketStore.resetEventsForCurrentLanguage()
            syncWidgetLanguage()
        }
        .onOpenURL(perform: openDeepLink)
        .onReceive(NotificationCenter.default.publisher(for: .goldLensQuickAction)) { notification in
            guard let action = notification.object as? GoldLensQuickAction else { return }
            applyQuickAction(action)
        }
        .onReceive(NotificationCenter.default.publisher(for: .goldLensReportBugRequested)) { _ in
            showBugReport = true
        }
        .background(ShakeDetector { showBugReport = true })
        .sheet(isPresented: $showBugReport) {
            BugReportView()
        }
    }

    private var language: AppLanguage { AppLanguage(rawValue: appLanguage) ?? .persian }

    private func openDeepLink(_ url: URL) {
        guard url.scheme == "goldlens" else { return }
        selectedTab = .market
        let path = url.path.lowercased()
        if path.contains("dollar") || path.contains("usd") { selectedAsset = .dollar }
        if path.contains("gold") { selectedAsset = .gold }
        if path.contains("euro") || path.contains("eur") { selectedAsset = .euro }
        if path.contains("silver") { selectedAsset = .silver }
    }

    private func syncWidgetLanguage() {
        SharedWidgetPreferences.saveLanguage(appLanguage)
        WidgetCenter.shared.reloadAllTimelines()
        GoldLensQuickActions.configure(language: language)
    }

    private func handleAppAppearance() {
        syncWidgetLanguage()
        // Make sure the delegate is installed (so banners show in the foreground)
        // and ask for permission once if alerts are on.
        _ = NotificationManager.shared
        if notificationsEnabled {
            Task { await NotificationManager.shared.requestAuthorization() }
        }
        if let action = GoldLensQuickActions.consumePendingAction() {
            applyQuickAction(action)
        }
    }

    private func applyQuickAction(_ action: GoldLensQuickAction) {
        selectedTab = action == .portfolio ? .portfolio : .market
        if action == .gold { selectedAsset = .gold }
        if action == .dollar { selectedAsset = .dollar }
    }
}

private enum AppTab: Hashable { case market, portfolio, settings }

extension Notification.Name {
    static let goldLensReportBugRequested = Notification.Name("goldLensReportBugRequested")
}

private struct MarketDashboardView: View {
    @Binding var notificationsEnabled: Bool
    @Binding var alertThreshold: Double
    @Binding var alertCooldownMinutes: Int
    @Binding var alertGold: Bool
    @Binding var alertDollar: Bool
    @Binding var alertEuro: Bool
    @Binding var alertSilver: Bool
    @Binding var alertRangeBreak: Bool
    @Binding var timeSensitiveAlerts: Bool
    @Binding var refreshMinutes: Int
    @Binding var rateMode: String
    @Binding var liveActivityEnabled: Bool
    let isRunningInPreview: Bool
    @Binding var selectedAsset: MarketAsset
    @State private var selectedRange: ChartRange = .week
    @State private var showAlertSheet = false
    @State private var showAllEvents = false
    @ObservedObject var marketStore: MarketStore

    private var asset: MarketSnapshot { marketStore.snapshot(for: selectedAsset) }

    /// Before the first successful download (and with no saved rates) the screen would
    /// show built-in demo numbers. Redact them instead of presenting them as real prices.
    private var isAwaitingFirstData: Bool {
        !marketStore.hasLiveData && marketStore.connectionMessage == nil
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    marketStatus
                    if let connectionMessage = marketStore.connectionMessage {
                        connectionNotice(connectionMessage)
                    }
                    assetPicker
                    Group {
                        priceCard
                        chartSection
                        signalsSection
                        analysisCard
                    }
                    .redacted(reason: isAwaitingFirstData ? .placeholder : [])
                    alertsCard
                    latestAlerts
                    disclaimer
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 28)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: refresh) {
                        Image(systemName: marketStore.isRefreshing ? "arrow.triangle.2.circlepath" : "arrow.clockwise")
                            .symbolEffect(.rotate, isActive: marketStore.isRefreshing)
                    }
                    .accessibilityLabel(appText("به‌روزرسانی نرخ‌ها", "Refresh rates"))
                    .disabled(marketStore.isRefreshing)
                }
            }
            .refreshable {
                await refreshMarket()
            }
        }
        .sheet(isPresented: $showAlertSheet) {
            AlertSettingsView(
                assetName: selectedAsset.displayName,
                isEnabled: $notificationsEnabled,
                threshold: $alertThreshold,
                cooldownMinutes: $alertCooldownMinutes,
                alertGold: $alertGold,
                alertDollar: $alertDollar,
                alertEuro: $alertEuro,
                alertSilver: $alertSilver,
                alertRangeBreak: $alertRangeBreak,
                timeSensitiveAlerts: $timeSensitiveAlerts
            )
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showAllEvents) {
            EventHistoryView(events: marketStore.events)
        }
        // Only the polling interval / source restart the loop; alert settings are read at refresh time.
        .task(id: "\(refreshMinutes)-\(rateMode)") {
            guard !isRunningInPreview else { return }
            while !Task.isCancelled {
                await refreshMarket()
                try? await Task.sleep(for: .seconds(Double(refreshMinutes) * 60))
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(appText("بازار آزاد", "Free Market"))
                .font(.largeTitle.bold())
            Text(appText("طلا و دلار را هوشمندانه دنبال کن", "Track gold and USD with clarity"))
                .foregroundStyle(.secondary)
            Text(appText("آخرین به‌روزرسانی: ", "Last updated: ") + marketStore.lastUpdated.formatted(date: .omitted, time: .shortened))
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var marketStatus: some View {
        let isLoading = marketStore.isRefreshing
        let hasProblem = marketStore.connectionMessage != nil
        let waiting = !marketStore.hasLiveData && !hasProblem
        let icon = isLoading ? "arrow.triangle.2.circlepath" : hasProblem ? "exclamationmark.triangle.fill" : waiting ? "clock" : "checkmark.circle.fill"
        let color: Color = isLoading ? .blue : hasProblem ? .orange : waiting ? .secondary : .green
        let text = isLoading
            ? appText("در حال به‌روزرسانی", "Refreshing")
            : hasProblem
                ? appText("اطلاعات بازار در دسترس نیست", "Market data unavailable")
                : waiting ? appText("در انتظار دریافت نرخ", "Waiting for rates") : appText("نرخ زنده دریافت شد", "Live rates received")
        return HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text)
            Spacer()
            Text(marketStore.sourceTitle)
                .foregroundStyle(.secondary)
        }
        .font(.caption.bold())
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background(color.opacity(0.10), in: Capsule())
    }

    private var assetPicker: some View {
        Picker(appText("دارایی", "Asset"), selection: $selectedAsset) {
            ForEach(MarketAsset.allCases) { market in
                Text(market.title).tag(market)
            }
        }
        .pickerStyle(.segmented)
    }

    private var priceCard: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Label(selectedAsset.displayName, systemImage: asset.icon)
                    .font(.headline)
                Spacer()
                Label(asset.changeText, systemImage: asset.change >= 0 ? "arrow.up.right" : "arrow.down.right")
                    .font(.subheadline.bold())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.white.opacity(0.17), in: Capsule())
            }
            HStack(alignment: .lastTextBaseline, spacing: 6) {
                Text(asset.price).font(.system(size: 36, weight: .bold, design: .rounded))
                Text(appText("تومان", "toman")).font(.headline).opacity(0.8)
            }
            Divider().overlay(.white.opacity(0.35))
            HStack {
                PriceFact(title: appText("بالاترین امروز", "Today's high"), value: asset.high)
                Spacer()
                PriceFact(title: appText("پایین‌ترین امروز", "Today's low"), value: asset.low)
                Spacer()
                PriceFact(title: appText("وضعیت داده", "Data status"), value: appText(asset.volume, "Available"))
            }
        }
        .padding(20)
        .foregroundStyle(.white)
        .background(asset.tint.gradient, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    private var chartPoints: [PricePoint] { asset.history(for: selectedRange) }

    private var chartSection: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text(appText("نمودار قیمت", "Price chart")).font(.headline)
                Spacer()
                Picker(appText("بازه", "Range"), selection: $selectedRange) {
                    ForEach(ChartRange.allCases) { range in Text(range.title).tag(range) }
                }
                .pickerStyle(.segmented)
                .frame(width: 200)
            }
            Chart(chartPoints) { point in
                AreaMark(x: .value("Day", point.date, unit: .day), y: .value("Price", point.value))
                    .foregroundStyle(asset.tint.opacity(0.16).gradient)
                LineMark(x: .value("Day", point.date, unit: .day), y: .value("Price", point.value))
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(asset.tint)
                    .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                if point.id == chartPoints.last?.id {
                    PointMark(x: .value("Day", point.date, unit: .day), y: .value("Price", point.value))
                        .foregroundStyle(asset.tint)
                        .symbolSize(65)
                }
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartYAxis { AxisMarks(position: .leading) }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                }
            }
            .chartXScale(range: .plotDimension(startPadding: 8, endPadding: 8))
            .frame(height: 210)
            if let unit = asset.chartUnitNote {
                Text(unit).font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .padding(18)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var signalsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(appText("شاخص‌های روند", "Trend indicators")).font(.headline)
            HStack(spacing: 10) {
                SignalTile(title: appText("روند ۷روزه", "7-day trend"), value: technicalAnalysis.trendLabel, icon: "waveform.path.ecg", tint: technicalAnalysis.tint)
                SignalTile(title: appText("نوسان", "Volatility"), value: technicalAnalysis.volatilityText, icon: "bolt.fill", tint: .orange)
                SignalTile(title: appText("کمترین قیمت ۱۴ روز", "14-day low"), value: technicalAnalysis.supportText(divisor: asset.chartDivisor), icon: "arrow.down.to.line", tint: .blue)
            }
        }
    }

    private var analysisCard: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Label(appText("تحلیل داده‌محور", "Data-driven analysis"), systemImage: "sparkles").font(.headline)
                Spacer()
                Text(technicalAnalysis.trendLabel)
                    .font(.caption.bold())
                    .foregroundStyle(technicalAnalysis.tint)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(technicalAnalysis.tint.opacity(0.12), in: Capsule())
            }
            HStack(spacing: 16) {
                ConfidenceRing(value: technicalAnalysis.rsi ?? 50, tint: technicalAnalysis.tint)
                VStack(alignment: .leading, spacing: 7) {
                    Text(technicalAnalysis.summary)
                    Text(technicalAnalysis.rsiExplanation)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            Label(appText("این بخش گذشتهٔ بازار را توضیح می‌دهد؛ پیش‌بینی یا پیشنهاد خرید و فروش نیست.", "This describes past market data; it is not a forecast or buying/selling advice."), systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(18)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var alertsCard: some View {
        Button { showAlertSheet = true } label: {
            HStack(spacing: 14) {
                Image(systemName: notificationsEnabled ? "bell.badge.fill" : "bell.slash")
                    .font(.title3).foregroundStyle(.orange)
                    .frame(width: 42, height: 42).background(.orange.opacity(0.12), in: Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text(appText("هشدار نوسان قیمت", "Price movement alert")).font(.headline).foregroundStyle(.primary)
                    Text(notificationsEnabled
                         ? appText("تغییر بیش از \(MarketNumberFormatter.decimal(alertThreshold))٪، حداکثر هر \(alertCooldownMinutes) دقیقه", "Moves above \(MarketNumberFormatter.decimal(alertThreshold))%, at most every \(alertCooldownMinutes) minutes")
                         : appText("هشدارها غیرفعال هستند", "Alerts are off"))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.forward").font(.caption.bold()).foregroundStyle(.tertiary)
            }
            .padding(16).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var latestAlerts: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(appText("آخرین رویدادها", "Latest events")).font(.headline)
                Spacer()
                Button(appText("مشاهده همه", "View all")) { showAllEvents = true }
                    .font(.caption).foregroundStyle(.indigo)
                    .disabled(marketStore.events.isEmpty)
            }
            if marketStore.events.isEmpty {
                Label(appText("هنوز رویداد واقعی ثبت نشده است.", "No live events have been recorded yet."), systemImage: "clock")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                ForEach(marketStore.events) { event in
                    HStack(spacing: 11) {
                        Image(systemName: event.icon).foregroundStyle(event.tint).frame(width: 24)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(event.title).font(.subheadline.weight(.medium))
                            Text(event.date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(18)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var disclaimer: some View {
        Text(appText("تحلیل‌ها قطعی نیستند و توصیهٔ خرید یا فروش به‌شمار نمی‌آیند. پیش از هر تصمیم مالی، داده را از منبع معتبر بررسی کنید.", "Analysis is not certain and is not investment advice. Verify data with a trusted source before financial decisions."))
            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: .infinity)
    }

    private func refresh() {
        Task {
            await refreshMarket()
        }
    }

    private func refreshMarket() async {
        await marketStore.refresh(
            rateMode: MarketRateMode(rawValue: rateMode) ?? .live,
            alerts: alertPreferences
        )
    }

    private var alertPreferences: AlertPreferences {
        var assets: Set<MarketAsset> = []
        if alertGold { assets.insert(.gold) }
        if alertDollar { assets.insert(.dollar) }
        if alertEuro { assets.insert(.euro) }
        if alertSilver { assets.insert(.silver) }
        return AlertPreferences(
            enabled: notificationsEnabled,
            threshold: alertThreshold,
            cooldownMinutes: alertCooldownMinutes,
            assets: assets,
            rangeBreak: alertRangeBreak,
            timeSensitive: timeSensitiveAlerts,
            liveActivity: liveActivityEnabled
        )
    }

    private var technicalAnalysis: MarketTechnicalAnalysis {
        MarketTechnicalAnalysis(series: asset.series, chartDivisor: asset.chartDivisor)
    }


    private func connectionNotice(_ message: String) -> some View {
        Label(message, systemImage: "wifi.exclamationmark")
            .font(.caption)
            .foregroundStyle(.orange)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct PortfolioView: View {
    @ObservedObject var marketStore: MarketStore
    @AppStorage("portfolioGoldGrams") private var goldGrams = 12.5
    @AppStorage("portfolioDollars") private var dollars = 300.0
    @FocusState private var focusedField: PortfolioField?

    private var goldValue: Double { max(0, goldGrams) * marketStore.snapshot(for: .gold).numericPrice }
    private var dollarValue: Double { max(0, dollars) * marketStore.snapshot(for: .dollar).numericPrice }
    private var totalValue: Double { goldValue + dollarValue }

    var body: some View {
        NavigationStack {
            Form {
                Section(appText("ارزش دارایی", "Portfolio value")) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(appText("مجموع تقریبی", "Estimated total")).font(.subheadline).foregroundStyle(.secondary)
                        Text(MarketNumberFormatter.toman(totalValue) + appText(" تومان", " toman"))
                            .font(.title.bold()).foregroundStyle(.indigo)
                    }
                    .padding(.vertical, 6)
                }
                Section(appText("موجودی شما", "Your holdings")) {
                    Text(appText("برای ویرایش، روی مقدار هر دارایی بزنید و عدد جدید را وارد کنید.", "Tap an amount to edit it, then enter the new value."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    HStack { Label(appText("طلای ۱۸ عیار", "18K gold"), systemImage: "circle.hexagongrid.fill").foregroundStyle(.orange); Spacer(); TextField(appText("گرم", "Grams"), value: $goldGrams, format: .number).multilineTextAlignment(.trailing).keyboardType(.decimalPad).focused($focusedField, equals: .gold); Text(appText("گرم", "g")).foregroundStyle(.secondary) }
                    HStack { Label(appText("دلار", "US dollar"), systemImage: "dollarsign.circle.fill").foregroundStyle(.blue); Spacer(); TextField(appText("تعداد", "Amount"), value: $dollars, format: .number).multilineTextAlignment(.trailing).keyboardType(.decimalPad).focused($focusedField, equals: .dollar); Text(appText("دلار", "USD")).foregroundStyle(.secondary) }
                }
                Section(appText("ترکیب دارایی", "Allocation")) {
                    PortfolioRow(title: appText("طلا", "Gold"), value: goldValue, total: totalValue, tint: .orange)
                    PortfolioRow(title: appText("دلار", "USD"), value: dollarValue, total: totalValue, tint: .blue)
                }
                Section(appText("یادآوری", "Note")) {
                    Text(appText("ارزش‌ها با نرخ‌های زنده محاسبه می‌شوند و کارمزد خرید و فروش را دربرنمی‌گیرند.", "Values use live rates and exclude trading fees."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .onTapGesture { dismissKeyboard() }
            .onChange(of: goldGrams) { _, value in if value < 0 { goldGrams = 0 } }
            .onChange(of: dollars) { _, value in if value < 0 { dollars = 0 } }
            .navigationTitle(appText("دارایی من", "Portfolio"))
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(appText("انجام شد", "Done")) { focusedField = nil }
                }
            }
        }
    }
}

private enum PortfolioField: Hashable { case gold, dollar }

private func dismissKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

/// Receives the system shake gesture without installing a global window subclass.
/// The view is visually empty and does not interfere with touch handling.
private struct ShakeDetector: UIViewControllerRepresentable {
    let onShake: () -> Void

    func makeUIViewController(context: Context) -> ShakeViewController {
        let controller = ShakeViewController()
        controller.onShake = onShake
        return controller
    }

    func updateUIViewController(_ uiViewController: ShakeViewController, context: Context) {
        uiViewController.onShake = onShake
    }
}

private final class ShakeViewController: UIViewController {
    var onShake: (() -> Void)?

    override var canBecomeFirstResponder: Bool { true }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        super.motionEnded(motion, with: event)
        guard motion == .motionShake else { return }
        onShake?()
    }
}

private struct BugReportView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var details = ""

    private var report: String {
        let language = appUsesEnglish ? "English" : "Persian"
        let device = UIDevice.current.model
        return """
        GoldLens bug report
        App language: \(language)
        Device: \(device)
        iOS: \(UIDevice.current.systemVersion)

        Details:
        \(details.isEmpty ? "(none provided)" : details)
        """
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(appText("شرح مشکل", "What happened?")) {
                    TextEditor(text: $details)
                        .frame(minHeight: 150)
                    Text(appText("اطلاعات حساس یا مالی را در گزارش وارد نکنید.", "Do not include financial or sensitive information."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section {
                    ShareLink(item: report) {
                        Label(appText("اشتراک‌گذاری گزارش", "Share report"), systemImage: "square.and.arrow.up")
                    }
                }
            }
            .navigationTitle(appText("گزارش مشکل", "Report a problem"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel(appText("بستن", "Close"))
                }
            }
        }
    }
}

private struct SettingsView: View {
    @Binding var notificationsEnabled: Bool
    @Binding var alertThreshold: Double
    @Binding var refreshMinutes: Int
    @Binding var rateMode: String
    @Binding var liveActivity: Bool
    @AppStorage("appLanguage") private var appLanguage = AppLanguage.persian.rawValue
    @State private var notificationTestStatus: String?

    var body: some View {
        NavigationStack {
            Form {
                Section(appText("زبان", "Language")) {
                    Picker(appText("زبان برنامه", "App language"), selection: $appLanguage) {
                        Text("فارسی").tag(AppLanguage.persian.rawValue)
                        Text("English").tag(AppLanguage.english.rawValue)
                    }
                    .pickerStyle(.segmented)
                }
                Section(appText("اعلان‌ها", "Notifications")) {
                    Toggle(appText("هشدار نوسان", "Movement alerts"), isOn: $notificationsEnabled)
                    Button(appText("آزمایش اعلان", "Test notification")) {
                        Task {
                            notificationTestStatus = await NotificationManager.shared.sendTestNotification()
                        }
                    }
                    if let notificationTestStatus {
                        Text(notificationTestStatus).font(.footnote).foregroundStyle(.secondary)
                    }
                    if notificationsEnabled {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(appText("آستانه هشدار: ", "Alert threshold: ") + MarketNumberFormatter.decimal(alertThreshold) + "%")
                            Slider(value: $alertThreshold, in: 0.5...5, step: 0.5)
                        }
                    }
                }
                Section(appText("دادهٔ بازار", "Market data")) {
                    Picker(appText("مرجع نرخ", "Rate source"), selection: $rateMode) {
                        ForEach(MarketRateMode.allCases) { mode in
                            Text(mode.title).tag(mode.rawValue)
                        }
                    }
                    Picker(appText("بازهٔ به‌روزرسانی", "Refresh interval"), selection: $refreshMinutes) {
                        Text(appText("۱ دقیقه", "1 minute")).tag(1)
                        Text(appText("۵ دقیقه", "5 minutes")).tag(5)
                        Text(appText("۱۵ دقیقه", "15 minutes")).tag(15)
                        Text(appText("۳۰ دقیقه", "30 minutes")).tag(30)
                    }
                    Toggle(appText("Live Activity قیمت طلا", "Gold price Live Activity"), isOn: $liveActivity)
                    LabeledContent(appText("نوع نرخ", "Rate type"), value: appText("بازار آزاد", "Open market"))
                    Text(appText("هر دو حالت از TGJU استفاده می‌کنند: «زنده» نرخ لحظه‌ای را با تاریخچهٔ روزانه تطبیق می‌دهد و «تاریخچهٔ تأییدشده» فقط دادهٔ روزانه را نمایش می‌دهد.", "Both options use TGJU: Live validates a current quote with daily history, while Verified history uses only daily market data."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section(appText("درباره تحلیل", "About analysis")) {
                    Text(appText("روند و نوسان از ۳۰ قیمت بسته‌شدن روزانهٔ منبع بازار محاسبه می‌شوند. هیچ مدلی نمی‌تواند آیندهٔ قیمت را قطعی پیش‌بینی کند.", "Trend and volatility are calculated from the market source's 30 daily closing prices. No model can predict future prices with certainty."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section(appText("بازخورد", "Feedback")) {
                    Button {
                        NotificationCenter.default.post(name: .goldLensReportBugRequested, object: nil)
                    } label: {
                        Label(appText("گزارش مشکل", "Report a problem"), systemImage: "ladybug")
                    }
                    Text(appText("با تکان‌دادن گوشی نیز همین فرم باز می‌شود. گزارش فقط پس از اشتراک‌گذاری شما ارسال می‌شود.", "Shaking the phone also opens this form. Nothing is sent until you choose to share it."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(appText("تنظیمات", "Settings"))
            .onChange(of: notificationsEnabled) { _, enabled in
                if enabled { Task { await NotificationManager.shared.requestAuthorization() } }
            }
        }
    }
}

private struct PriceFact: View {
    let title: String
    let value: String
    var body: some View { VStack(alignment: .leading, spacing: 5) { Text(title).font(.caption).opacity(0.72); Text(value).font(.caption.bold()) } }
}

private struct SignalTile: View {
    let title: String
    let value: String
    let icon: String
    let tint: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(value).font(.caption.bold())
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(13)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

private struct EventHistoryView: View {
    let events: [MarketEvent]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if events.isEmpty {
                    ContentUnavailableView(
                        appText("رویدادی ثبت نشده", "No events yet"),
                        systemImage: "clock",
                        description: Text(appText("بعد از تغییر واقعی نرخ، رویدادها اینجا نمایش داده می‌شوند.", "Events appear here after a real market-rate change."))
                    )
                } else {
                    List(events) { event in
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(event.title)
                                Text(event.date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: event.icon).foregroundStyle(event.tint)
                        }
                    }
                }
            }
            .navigationTitle(appText("همهٔ رویدادها", "All events"))
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(appText("بستن", "Close")) } }
        }
    }
}

private struct ConfidenceRing: View {
    let value: Double
    let tint: Color
    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 8)
            Circle().trim(from: 0, to: value / 100).stroke(tint, style: StrokeStyle(lineWidth: 8, lineCap: .round)).rotationEffect(.degrees(-90))
            Text("RSI\n\(MarketNumberFormatter.decimal(value, digits: 0))")
                .font(.caption2.bold())
                .multilineTextAlignment(.center)
        }
        .frame(width: 58, height: 58)
    }
}

private struct PortfolioRow: View {
    let title: String
    let value: Double
    let total: Double
    let tint: Color
    var portion: Double { total == 0 ? 0 : value / total }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(title)
                Spacer()
                Text(appUsesEnglish ? "\(Int(portion * 100))%" : "\(MarketNumberFormatter.decimal(portion * 100, digits: 0))٪")
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: portion).tint(tint)
        }
    }
}

private struct AlertSettingsView: View {
    let assetName: String
    @Binding var isEnabled: Bool
    @Binding var threshold: Double
    @Binding var cooldownMinutes: Int
    @Binding var alertGold: Bool
    @Binding var alertDollar: Bool
    @Binding var alertEuro: Bool
    @Binding var alertSilver: Bool
    @Binding var alertRangeBreak: Bool
    @Binding var timeSensitiveAlerts: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var testStatus: String?
    var body: some View {
        NavigationStack {
            Form {
                Section(appText("اعلان‌ها", "Notifications")) {
                    Toggle(appText("هشدار نوسان بازار", "Market movement alerts"), isOn: $isEnabled)
                    Text(appText("مجوز banner، صدا و badge در تنظیمات iPhone مدیریت می‌شود.", "Banner, sound and badge permissions are managed in iPhone Settings."))
                        .font(.footnote).foregroundStyle(.secondary)
                    Button(appText("ارسال اعلان آزمایشی", "Send test notification")) {
                        Task { testStatus = await NotificationManager.shared.sendTestNotification() }
                    }
                    if let testStatus {
                        Text(testStatus).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section(appText("حساسیت", "Sensitivity")) {
                    Slider(value: $threshold, in: 0.5...5, step: 0.5)
                    Text(appText("برای تغییر بیش از \(MarketNumberFormatter.decimal(threshold))٪ هشدار بده.", "Alert when the move exceeds \(MarketNumberFormatter.decimal(threshold))%.")) .font(.footnote).foregroundStyle(.secondary)
                }
                Section(appText("دارایی‌ها و رویدادها", "Assets and events")) {
                    Toggle(appText("طلا", "Gold"), isOn: $alertGold)
                    Toggle(appText("دلار", "USD"), isOn: $alertDollar)
                    Toggle(appText("یورو", "EUR"), isOn: $alertEuro)
                    Toggle(appText("نقرهٔ ۹۲۵", "Silver (925)"), isOn: $alertSilver)
                    Toggle(appText("عبور از سقف یا کف ۱۴ روز اخیر", "Crossing the 14-day high or low"), isOn: $alertRangeBreak)
                    Text(appText("سقف و کف ۱۴ روزه فقط بیشترین و کمترین قیمت ثبت‌شده در ۱۴ روز اخیر هستند؛ پیش‌بینی قیمت نیستند.", "The 14-day high and low are simply the highest and lowest recorded prices over 14 days, not a forecast."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section(appText("زمان‌بندی", "Timing")) {
                    Picker(appText("حداقل فاصلهٔ تکرار", "Minimum repeat interval"), selection: $cooldownMinutes) {
                        Text(appText("۲۰ دقیقه", "20 minutes")).tag(20)
                        Text(appText("۱ ساعت", "1 hour")).tag(60)
                        Text(appText("۴ ساعت", "4 hours")).tag(240)
                        Text(appText("۱ روز", "1 day")).tag(1_440)
                    }
                    Toggle(appText("هشدار حساس به زمان", "Time-sensitive alerts"), isOn: $timeSensitiveAlerts)
                    Text(appText("فقط برای هشدارهای فعال استفاده می‌شود؛ iOS و حالت Focus ممکن است نمایش آن را محدود کنند.", "Used only for enabled alerts; iOS and Focus settings can still limit delivery."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle(appText("تنظیم هشدار", "Alert settings"))
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(appText("بستن", "Close")) } }
            .onChange(of: isEnabled) { _, enabled in
                if enabled { Task { await NotificationManager.shared.requestAuthorization() } }
            }
        }
    }
}

private enum MarketAsset: String, CaseIterable, Identifiable {
    case gold, dollar, euro, silver
    var id: String { rawValue }
    var title: String {
        switch self {
        case .gold: appText("طلا", "Gold")
        case .dollar: appText("دلار", "USD")
        case .euro: appText("یورو", "EUR")
        case .silver: appText("نقره", "Silver")
        }
    }
    var displayName: String {
        switch self {
        case .gold: appText("هر گرم طلای ۱۸ عیار", "18K gold (per gram)")
        case .dollar: appText("دلار آزاد", "US dollar (open market)")
        case .euro: appText("یورو آزاد", "Euro (open market)")
        case .silver: appText("هر گرم نقرهٔ ۹۲۵", "Silver 925 (per gram)")
        }
    }
    /// Key of the asset inside TGJU's live `ajax.json` feed and its daily-history endpoint.
    var tgjuKey: String {
        switch self {
        case .gold: "geram18"
        case .dollar: "price_dollar_rl"
        case .euro: "price_eur"
        case .silver: "silver_925"
        }
    }
    var historyURL: URL {
        URL(string: "https://api.tgju.org/v1/market/indicator/summary-table-data/\(tgjuKey)")!
    }
    var snapshot: MarketSnapshot {
        switch self {
        case .gold: .gold
        case .dollar: .dollar
        case .euro: .euro
        case .silver: .silver
        }
    }
}

private enum ChartRange: String, CaseIterable, Identifiable {
    case week, fortnight, month
    var id: String { rawValue }
    /// Number of daily closing prices shown.
    var days: Int {
        switch self {
        case .week: return 7
        case .fortnight: return 14
        case .month: return 30
        }
    }
    var title: String {
        switch self {
        case .week: return appText("۷روز", "7D")
        case .fortnight: return appText("۱۴روز", "14D")
        case .month: return appText("۱ماه", "1M")
        }
    }
}

private enum MarketRateMode: String, CaseIterable, Identifiable {
    case live, verifiedHistory
    var id: String { rawValue }
    var title: String {
        switch self {
        case .live: appText("TGJU زنده + تطبیق تاریخچه", "TGJU live + history check")
        case .verifiedHistory: appText("TGJU تاریخچهٔ تأییدشده", "TGJU verified history")
        }
    }
}

enum AppLanguage: String {
    case persian = "fa"
    case english = "en"

    var locale: Locale { Locale(identifier: rawValue == "fa" ? "fa_IR" : "en_US") }
    var layoutDirection: LayoutDirection { self == .persian ? .rightToLeft : .leftToRight }
}

private func appText(_ persian: String, _ english: String) -> String {
    (AppLanguage(rawValue: UserDefaults.standard.string(forKey: "appLanguage") ?? "fa") ?? .persian) == .english ? english : persian
}

/// Keychain access groups are available to both the app and its extension under
/// the existing development profile, unlike UserDefaults which is sandboxed per target.
private enum SharedWidgetPreferences {
    private static let accessGroup = "V43P5A89S8.com.arshia.goldlens.shared"
    private static let service = "com.arshia.goldlens.preferences"
    private static let account = "appLanguage"
    private static let widgetRatesAccount = "widgetRates"

    static func saveLanguage(_ language: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: accessGroup
        ]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(language.utf8)
        SecItemAdd(item as CFDictionary, nil)
    }

    static func saveWidgetRates(gold: String, dollar: String) {
        guard let data = try? JSONEncoder().encode(["gold": gold, "dollar": dollar]) else { return }
        save(data, account: widgetRatesAccount)
    }

    private static func save(_ data: Data, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: accessGroup
        ]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = data
        SecItemAdd(item as CFDictionary, nil)
    }
}

private var appUsesEnglish: Bool {
    (AppLanguage(rawValue: UserDefaults.standard.string(forKey: "appLanguage") ?? "fa") ?? .persian) == .english
}

private struct MarketSnapshot {
    let kind: MarketAsset
    let name: String
    let icon: String
    let tint: Color
    let price: String
    let numericPrice: Double
    let chartDivisor: Double
    let high: String
    let low: String
    let volume: String
    let change: Double
    let changeText: String
    let outlook: String
    let outlookColor: Color
    let confidence: Double
    let trendStrength: String
    let volatility: String
    let support: String
    let analysis: String
    let series: [Int]

    /// Short unit note for the chart axis (values are scaled by `chartDivisor`).
    var chartUnitNote: String? {
        chartDivisor == 1_000 ? appText("محور قیمت: هزار تومان", "Price axis: thousand toman") : nil
    }

    /// A transparent, on-device signal based on the visible price history.
    /// It deliberately does not claim to predict the market or require a remote AI service.
    var dataDrivenAnalysis: String {
        MarketInsight.summary(for: series, priceDivisor: chartDivisor, english: appUsesEnglish)
    }

    func updated(with quote: MarketQuote) -> MarketSnapshot {
        let chartPrice = Int((quote.price / chartDivisor).rounded())
        let priceChange = quote.changePercent ?? ((quote.price - numericPrice) / numericPrice) * 100
        let newSeries = quote.history.isEmpty
            ? Array((series + [chartPrice]).suffix(30))
            : quote.history.map { Int(($0 / chartDivisor).rounded()) }
        return MarketSnapshot(
            kind: kind, name: name, icon: icon, tint: tint, price: MarketNumberFormatter.toman(quote.price), numericPrice: quote.price,
            chartDivisor: chartDivisor, high: MarketNumberFormatter.toman(quote.high ?? quote.price),
            low: MarketNumberFormatter.toman(quote.low ?? quote.price), volume: volume, change: priceChange,
            changeText: MarketNumberFormatter.percent(priceChange), outlook: priceChange >= 0 ? "متمایل به رشد" : "محتاطانه نزولی",
            outlookColor: priceChange >= 0 ? .green : .red, confidence: min(85, max(52, confidence + abs(priceChange) * 5)),
            trendStrength: priceChange >= 0 ? "مثبت" : "ضعیف", volatility: abs(priceChange) > 1 ? "زیاد" : "متوسط",
            support: support, analysis: priceChange >= 0 ? "آخرین به‌روزرسانی حرکت صعودی را نشان می‌دهد؛ روند را در بازه‌های بعدی نیز دنبال کنید." : "آخرین به‌روزرسانی افت قیمت را نشان می‌دهد؛ نوسان کوتاه‌مدت همچنان محتمل است.",
            series: newSeries
        )
    }

    /// One point per stored daily close, dated backwards from today.
    func history(for range: ChartRange) -> [PricePoint] {
        let values = Array(series.suffix(range.days))
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        return values.enumerated().map { offset, value in
            let daysAgo = values.count - 1 - offset
            let date = calendar.date(byAdding: .day, value: -daysAgo, to: today) ?? today
            return PricePoint(date: date, value: value)
        }
    }

    var localizedName: String { kind.displayName }

    static let gold = MarketSnapshot(
        kind: .gold, name: "هر گرم طلای ۱۸ عیار", icon: "circle.hexagongrid.fill", tint: .orange, price: "۱۷٬۸۴۸٬۵۰۰", numericPrice: 17_848_500, chartDivisor: 1_000,
        high: "۱۷٬۹۰۰٬۰۰۰", low: "۱۷٬۷۰۰٬۰۰۰", volume: "متوسط", change: 1.8, changeText: "۱٫۸٪+", outlook: "متمایل به رشد", outlookColor: .green, confidence: 68,
        trendStrength: "مثبت", volatility: "متوسط", support: "۱۷٫۷ م", analysis: "شتاب کوتاه‌مدت مثبت است و قیمت بالاتر از میانگین هفته قرار دارد. نوسان همچنان بالاست.",
        series: [17_240, 17_350, 17_420, 17_310, 17_500, 17_460, 17_610, 17_540, 17_650, 17_570, 17_720, 17_690, 17_849]
    )
    static let dollar = MarketSnapshot(
        kind: .dollar, name: "دلار آزاد", icon: "dollarsign.circle.fill", tint: .blue, price: "۱۸۴٬۳۸۵", numericPrice: 184_385, chartDivisor: 1,
        high: "۱۸۵٬۲۰۰", low: "۱۸۳٬۹۰۰", volume: "زیاد", change: -0.6, changeText: "۰٫۶٪−", outlook: "محتاطانه نزولی", outlookColor: .red, confidence: 57,
        trendStrength: "ضعیف", volatility: "زیاد", support: "۱۸۴٬۲۰۰", analysis: "فشار فروش در دو روز اخیر بیشتر شده است. شکست محدودهٔ حمایتی می‌تواند افت بیشتری ایجاد کند.",
        series: [183_400, 183_700, 184_100, 184_300, 184_000, 184_700, 184_500, 184_200, 184_800, 184_100, 184_000, 184_600, 184_385]
    )
    // Built-in placeholders shown (redacted) until the first live download.
    static let euro = MarketSnapshot(
        kind: .euro, name: "یورو آزاد", icon: "eurosign.circle.fill", tint: .indigo, price: "۲۱۵٬۰۰۰", numericPrice: 215_000, chartDivisor: 1,
        high: "۲۱۶٬۰۰۰", low: "۲۱۴٬۰۰۰", volume: "متوسط", change: 0, changeText: "۰٪+", outlook: "خنثی", outlookColor: .orange, confidence: 55,
        trendStrength: "ضعیف", volatility: "متوسط", support: "۲۱۴٬۰۰۰", analysis: "",
        series: [213_800, 214_200, 214_900, 214_500, 215_300, 215_100, 214_800, 215_400, 215_000]
    )
    static let silver = MarketSnapshot(
        kind: .silver, name: "هر گرم نقرهٔ ۹۲۵", icon: "circle.grid.2x2.fill", tint: .gray, price: "۱۲۰٬۰۰۰", numericPrice: 120_000, chartDivisor: 1,
        high: "۱۲۱٬۰۰۰", low: "۱۱۹٬۰۰۰", volume: "متوسط", change: 0, changeText: "۰٪+", outlook: "خنثی", outlookColor: .orange, confidence: 55,
        trendStrength: "ضعیف", volatility: "متوسط", support: "۱۱۹٬۰۰۰", analysis: "",
        series: [118_900, 119_400, 119_800, 119_500, 120_200, 120_100, 119_900, 120_300, 120_000]
    )
}

private enum MarketInsight {
    static func summary(for series: [Int], priceDivisor _: Double, english: Bool) -> String {
        guard let first = series.suffix(7).first, let last = series.last, first != 0 else {
            return english ? "Not enough market history is available to calculate a trend." : "دادهٔ کافی برای تحلیل روند هنوز در دسترس نیست."
        }
        let window = Array(series.suffix(7))
        let momentum = (Double(last - first) / Double(first)) * 100
        let mean = window.map(Double.init).reduce(0, +) / Double(window.count)
        let variance = window.map { pow(Double($0) - mean, 2) }.reduce(0, +) / Double(window.count)
        let volatility = sqrt(variance) / max(mean, 1) * 100
        let direction = momentum >= 0 ? (english ? "upward" : "صعودی") : (english ? "downward" : "نزولی")
        let risk = volatility > 1.2 ? (english ? "Volatility is high" : "نوسان بالا") : (english ? "Volatility is contained" : "نوسان کنترل‌شده")
        let roundedMomentum = abs(momentum).formatted(.number.precision(.fractionLength(1)))
        return english
            ? "The recent seven-day trend is \(direction) (\(roundedMomentum)%). \(risk). This is calculated from market prices, not investment advice."
            : "روند هفت دادهٔ اخیر \(direction) است (\(roundedMomentum)٪). \(risk)؛ این نتیجه از تغییرات قیمت محاسبه می‌شود و توصیهٔ سرمایه‌گذاری نیست."
    }
}

/// Technical metrics calculated locally from the received closing-price series.
/// They are descriptive, never a trading recommendation.
private struct MarketTechnicalAnalysis {
    let series: [Int]
    let chartDivisor: Double

    init(series: [Int], chartDivisor: Double) {
        self.series = series
        self.chartDivisor = chartDivisor
    }

    private var recent: [Int] { Array(series.suffix(7)) }
    private var momentum: Double {
        guard let first = recent.first, let last = recent.last, first != 0 else { return 0 }
        return (Double(last - first) / Double(first)) * 100
    }
    private var average7: Double? {
        guard recent.count >= 2 else { return nil }
        return recent.map(Double.init).reduce(0, +) / Double(recent.count)
    }
    private var average30: Double? {
        guard series.count >= 14 else { return nil }
        return series.map(Double.init).reduce(0, +) / Double(series.count)
    }
    private var volatility: Double {
        guard recent.count >= 3 else { return 0 }
        let returns = zip(recent.dropFirst(), recent).compactMap { previous, current -> Double? in
            guard previous != 0 else { return nil }
            return (Double(current - previous) / Double(previous)) * 100
        }
        guard !returns.isEmpty else { return 0 }
        let mean = returns.reduce(0, +) / Double(returns.count)
        return sqrt(returns.map { pow($0 - mean, 2) }.reduce(0, +) / Double(returns.count))
    }
    var rsi: Double? {
        let window = Array(series.suffix(15))
        guard window.count >= 15 else { return nil }
        let moves = zip(window.dropFirst(), window).map { Double($1 - $0) }
        let gains = moves.map { max($0, 0) }.reduce(0, +) / Double(moves.count)
        let losses = moves.map { max(-$0, 0) }.reduce(0, +) / Double(moves.count)
        guard losses > 0 else { return 100 }
        let relativeStrength = gains / losses
        return 100 - (100 / (1 + relativeStrength))
    }
    private var isUptrend: Bool {
        guard let average7, let average30 else { return momentum >= 0 }
        return average7 >= average30 && momentum >= 0
    }
    var tint: Color { momentum > 0.15 ? .green : momentum < -0.15 ? .red : .orange }
    var trendLabel: String {
        if momentum > 0.15 { return appText("صعودی", "Upward") }
        if momentum < -0.15 { return appText("نزولی", "Downward") }
        return appText("خنثی", "Neutral")
    }
    var volatilityText: String {
        let value = MarketNumberFormatter.decimal(volatility)
        return appUsesEnglish ? "\(value)%" : "\(value)٪"
    }
    func supportText(divisor: Double) -> String {
        let support = Double(series.suffix(14).min() ?? series.last ?? 0) * divisor
        return MarketNumberFormatter.toman(support)
    }
    var summary: String {
        let move = MarketNumberFormatter.decimal(abs(momentum))
        let relationship: String
        if average30 == nil {
            relationship = appText("هنوز دادهٔ کافی برای مقایسه با روند بلندمدت نداریم", "there is not enough history yet to compare a longer-term trend")
        } else {
            relationship = isUptrend
                ? appText("میانگین قیمت ۷ روز اخیر از میانگین بلندمدت بالاتر است", "the 7-day average price is above the longer-term average")
                : appText("میانگین قیمت ۷ روز اخیر از میانگین بلندمدت پایین‌تر است", "the 7-day average price is below the longer-term average")
        }
        return appUsesEnglish
            ? "Over the last 7 days, the price is \(move)% \(momentum >= 0 ? "higher" : "lower"). \(relationship). Daily price variability is \(volatilityText)."
            : "قیمت در ۷ روز گذشته \(move)٪ \(momentum >= 0 ? "بیشتر" : "کمتر") شده است. \(relationship). نوسان روزانهٔ قیمت \(volatilityText) است."
    }

    var rsiExplanation: String {
        guard let rsi else {
            return appText("RSI پس از ثبت دست‌کم ۱۵ قیمت روزانه محاسبه می‌شود.", "RSI is calculated after at least 15 daily prices are available.")
        }
        let value = MarketNumberFormatter.decimal(rsi, digits: 0)
        return appUsesEnglish
            ? "RSI measures the balance of recent buying and selling on a 0–100 scale. The current value is \(value); values near 50 are broadly balanced."
            : "RSI شاخصی از ۰ تا ۱۰۰ برای سنجش تعادل خرید و فروش اخیر است. مقدار فعلی \(value) است؛ عدد نزدیک ۵۰ معمولاً تعادل نسبی را نشان می‌دهد."
    }
}

private struct PricePoint: Identifiable { let date: Date; let value: Int; var id: Date { date } }

private struct MarketQuote {
    let price: Double
    let high: Double?
    let low: Double?
    let changePercent: Double?
    let history: [Double]
}

/// What the user chose in the alert sheet; passed into every refresh so alert
/// rules are always evaluated with the current settings.
private struct AlertPreferences {
    var enabled: Bool
    var threshold: Double
    var cooldownMinutes: Int
    var assets: Set<MarketAsset>
    var rangeBreak: Bool
    var timeSensitive: Bool
    var liveActivity: Bool
}

@MainActor
private final class MarketStore: ObservableObject {
    @Published private(set) var lastUpdated = Date()
    @Published private(set) var isRefreshing = false
    @Published private(set) var hasLiveData = false
    @Published private(set) var sourceTitle = appText("منبع عمومی", "Public source")
    @Published private(set) var connectionMessage: String?
    @Published private(set) var events: [MarketEvent] = []

    @Published private var snapshots: [MarketAsset: MarketSnapshot] =
        Dictionary(uniqueKeysWithValues: MarketAsset.allCases.map { ($0, $0.snapshot) })
    private var lastAlertDate: [String: Date] = [:]
    private var hasReceivedInitialQuotes = false
    private var isUsingOfflineCache = false

    init() {
        guard let cache = OfflineMarketCache.load() else { return }
        for asset in MarketAsset.allCases {
            guard let price = cache.prices[asset.rawValue], let base = snapshots[asset] else { continue }
            snapshots[asset] = base.updated(with: MarketQuote(
                price: price, high: nil, low: nil,
                changePercent: cache.changes[asset.rawValue] ?? 0, history: []
            ))
        }
        lastUpdated = cache.updatedAt
        isUsingOfflineCache = true
        sourceTitle = appText("آخرین دادهٔ ذخیره‌شده", "Last saved rates")
        connectionMessage = appText("اینترنت در دسترس نیست؛ آخرین نرخ ذخیره‌شده نمایش داده می‌شود.", "Internet connection is unavailable. The last saved rates are shown.")
    }

    func snapshot(for asset: MarketAsset) -> MarketSnapshot {
        snapshots[asset] ?? asset.snapshot
    }

    func refresh(rateMode: MarketRateMode, alerts: AlertPreferences) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let result = await MarketDataClient.fetchQuotes(mode: rateMode)
        guard case let .success(remoteQuotes) = result else {
            isUsingOfflineCache = true
            sourceTitle = appText("منبع نرخ در دسترس نیست", "Rate source unavailable")
            connectionMessage = appText("اینترنت یا منبع نرخ در دسترس نیست؛ آخرین نرخ ذخیره‌شده نمایش داده می‌شود.", "The internet connection or rate source is unavailable. The last saved rates are shown.")
            return
        }

        isUsingOfflineCache = false
        hasLiveData = true
        sourceTitle = rateMode.title
        connectionMessage = nil

        // The first download is compared with built-in/cached numbers, so it must not
        // raise alerts or "events".
        let isFirstLoad = !hasReceivedInitialQuotes

        for asset in MarketAsset.allCases {
            guard let quote = remoteQuotes[asset] else { continue }
            let current = snapshot(for: asset)
            let hasMeaningfulPriceChange = !isFirstLoad
                && current.numericPrice > 0
                && abs(quote.price - current.numericPrice) / current.numericPrice >= 0.0001
            let updated = current.updated(with: quote)
            snapshots[asset] = updated

            if asset == .gold {
                await MarketLiveActivityManager.shared.update(with: updated, enabled: alerts.liveActivity)
            }

            if !isFirstLoad, alerts.enabled, alerts.assets.contains(asset),
               await NotificationManager.shared.canPostAlerts() {
                await evaluateAlerts(for: asset, updated: updated, quote: quote, alerts: alerts)
            }

            if hasMeaningfulPriceChange {
                let direction = updated.change >= 0 ? appText("افزایش", "Increase") : appText("کاهش", "Decrease")
                events.removeAll { $0.asset == asset }
                events.insert(
                    MarketEvent(
                        asset: asset,
                        title: "\(direction) \(asset.title): \(updated.changeText)",
                        date: .now,
                        icon: updated.change >= 0 ? "arrow.up.right.circle.fill" : "arrow.down.right.circle.fill",
                        tint: updated.outlookColor
                    ),
                    at: 0
                )
            }
        }

        events = Array(events.prefix(8))
        hasReceivedInitialQuotes = true
        lastUpdated = Date()

        var prices: [String: Double] = [:]
        var changes: [String: Double] = [:]
        for asset in MarketAsset.allCases {
            let snapshot = snapshot(for: asset)
            prices[asset.rawValue] = snapshot.numericPrice
            changes[asset.rawValue] = snapshot.change
        }
        OfflineMarketCache.save(prices: prices, changes: changes, updatedAt: lastUpdated)
        SharedWidgetPreferences.saveWidgetRates(
            gold: snapshot(for: .gold).price,
            dollar: snapshot(for: .dollar).price
        )
        SpotlightIndexer.index(snapshots: snapshots)
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: Alerts

    private func evaluateAlerts(for asset: MarketAsset, updated: MarketSnapshot, quote: MarketQuote, alerts: AlertPreferences) async {
        // 1) Movement above the chosen threshold.
        let moveKey = "\(asset.rawValue)-move"
        if abs(updated.change) >= alerts.threshold,
           canSendAlert(key: moveKey, cooldownMinutes: alerts.cooldownMinutes) {
            await NotificationManager.shared.sendAlert(
                id: moveKey,
                title: appText("هشدار نوسان \(asset.displayName)", "\(asset.displayName) movement alert"),
                body: appText("قیمت به \(updated.price) تومان رسید (\(updated.changeText)).", "Price reached \(updated.price) toman (\(updated.changeText))."),
                timeSensitive: alerts.timeSensitive
            )
            lastAlertDate[moveKey] = .now
        }

        // 2) Crossing the highest / lowest price of the previous 14 daily closes.
        guard alerts.rangeBreak else { return }
        let window = Array(updated.series.dropLast().suffix(14))
        guard window.count >= 7, let high = window.max(), let low = window.min() else { return }
        let latest = Int((quote.price / updated.chartDivisor).rounded())
        let rangeKey = "\(asset.rawValue)-range"
        guard latest > high || latest < low,
              canSendAlert(key: rangeKey, cooldownMinutes: alerts.cooldownMinutes) else { return }
        let above = latest > high
        await NotificationManager.shared.sendAlert(
            id: rangeKey,
            title: appText("عبور از محدودهٔ ۱۴ روزه", "14-day range break"),
            body: above
                ? appText("\(asset.displayName) از بالاترین قیمت ۱۴ روز اخیر عبور کرد: \(updated.price) تومان.", "\(asset.displayName) moved above its 14-day high: \(updated.price) toman.")
                : appText("\(asset.displayName) از پایین‌ترین قیمت ۱۴ روز اخیر پایین‌تر رفت: \(updated.price) تومان.", "\(asset.displayName) moved below its 14-day low: \(updated.price) toman."),
            timeSensitive: alerts.timeSensitive
        )
        lastAlertDate[rangeKey] = .now
    }

    private func canSendAlert(key: String, cooldownMinutes: Int) -> Bool {
        guard let date = lastAlertDate[key] else { return true }
        return Date().timeIntervalSince(date) >= Double(cooldownMinutes) * 60
    }

    func resetEventsForCurrentLanguage() {
        // Events are display text. Clear old-language items instead
        // of showing a mixed-language history after a language change.
        events = []
        sourceTitle = isUsingOfflineCache
            ? appText("آخرین دادهٔ ذخیره‌شده", "Last saved rates")
            : sourceTitle
        if isUsingOfflineCache {
            connectionMessage = appText("اینترنت یا منبع نرخ در دسترس نیست؛ آخرین نرخ ذخیره‌شده نمایش داده می‌شود.", "The internet connection or rate source is unavailable. The last saved rates are shown.")
        }
    }
}

private struct OfflineMarketCache: Codable {
    let prices: [String: Double]
    let changes: [String: Double]
    let updatedAt: Date
    private static let key = "offlineMarketCache.v2"
    private static let legacyKey = "offlineMarketCache.v1"

    /// Format used before euro/silver existed.
    private struct Legacy: Codable {
        let goldPrice: Double
        let dollarPrice: Double
        let updatedAt: Date
    }

    static func load() -> OfflineMarketCache? {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: key),
           let cache = try? JSONDecoder().decode(OfflineMarketCache.self, from: data) {
            return cache
        }
        if let data = defaults.data(forKey: legacyKey),
           let old = try? JSONDecoder().decode(Legacy.self, from: data) {
            return OfflineMarketCache(
                prices: [MarketAsset.gold.rawValue: old.goldPrice, MarketAsset.dollar.rawValue: old.dollarPrice],
                changes: [:],
                updatedAt: old.updatedAt
            )
        }
        return nil
    }

    static func save(prices: [String: Double], changes: [String: Double], updatedAt: Date) {
        let cache = OfflineMarketCache(prices: prices, changes: changes, updatedAt: updatedAt)
        guard let data = try? JSONEncoder().encode(cache) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

private enum MarketDataClient {
    private static let liveURL = URL(string: "https://call.tgju.org/ajax.json")!

    static func fetchQuotes(mode: MarketRateMode) async -> Result<[MarketAsset: MarketQuote], Error> {
        do {
            // Daily history feeds the local indicators. It is much larger than the live
            // endpoint, so a slow/failed history response must never hide a valid live rate.
            async let histories = fetchHistories()

            if mode == .live {
                let live = try parseLiveQuotes(from: await request(liveURL, timeout: 8))
                // Gold and USD are required; euro / silver are optional extras.
                guard live[.gold] != nil, live[.dollar] != nil else { throw MarketDataError.unavailable }

                let history = await histories
                var quotes: [MarketAsset: MarketQuote] = [:]
                for (asset, liveQuote) in live {
                    quotes[asset] = MarketQuote(
                        price: liveQuote.price,
                        high: liveQuote.high,
                        low: liveQuote.low,
                        changePercent: liveQuote.changePercent,
                        history: history[asset]?.history ?? []
                    )
                }
                return .success(quotes)
            }

            let history = await histories
            guard history[.gold] != nil, history[.dollar] != nil else { throw MarketDataError.unavailable }
            return .success(history)
        } catch {
            return .failure(error)
        }
    }

    /// Downloads the daily table of every asset in parallel; failures simply leave an asset out.
    private static func fetchHistories() async -> [MarketAsset: MarketQuote] {
        await withTaskGroup(of: (MarketAsset, MarketQuote?).self) { group in
            for asset in MarketAsset.allCases {
                let url = asset.historyURL
                group.addTask { @MainActor in
                    guard let data = try? await request(url, timeout: 10) else { return (asset, nil) }
                    return (asset, try? parseFallbackQuote(from: data))
                }
            }
            var result: [MarketAsset: MarketQuote] = [:]
            for await (asset, quote) in group {
                if let quote { result[asset] = quote }
            }
            return result
        }
    }

    private static func request(_ url: URL, timeout: TimeInterval = 20) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("GoldLens/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse, 200..<300 ~= response.statusCode else {
            throw MarketDataError.unavailable
        }
        return data
    }

    private static func parseLiveQuotes(from data: Data) throws -> [MarketAsset: MarketQuote] {
        let json = try JSONSerialization.jsonObject(with: data)
        guard let root = json as? [String: Any] else { throw URLError(.cannotParseResponse) }
        let current = root["current"] as? [String: Any] ?? root
        var quotes: [MarketAsset: MarketQuote] = [:]
        for asset in MarketAsset.allCases {
            if let parsed = quote(from: current[asset.tgjuKey]) {
                quotes[asset] = normalizeRial(parsed)
            }
        }
        return quotes
    }

    private static func parseFallbackQuote(from data: Data) throws -> MarketQuote {
        let json = try JSONSerialization.jsonObject(with: data)
        guard let root = json as? [String: Any],
              let rows = root["data"] as? [[Any]],
              let row = rows.first,
              row.count >= 4,
              let price = number(from: row[3]) else { throw URLError(.cannotParseResponse) }
        return normalizeRial(MarketQuote(
            price: price,
            high: row.count > 2 ? number(from: row[2]) : nil,
            low: row.count > 1 ? number(from: row[1]) : nil,
            changePercent: row.count > 5 ? number(from: row[5]) : nil,
            history: rows.prefix(30).reversed().compactMap { row in
                guard row.count > 3 else { return nil }
                return number(from: row[3])
            }
        ))
    }

    private static func quote(from value: Any?) -> MarketQuote? {
        guard let dictionary = value as? [String: Any],
              let price = number(from: dictionary["p"]) else { return nil }
        return MarketQuote(
            price: price,
            high: number(from: dictionary["h"]),
            low: number(from: dictionary["l"]),
            changePercent: number(from: dictionary["dp"]),
            history: []
        )
    }

    private static func number(from value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        guard let string = value as? String else { return nil }
        let englishDigits = string
            .replacingOccurrences(of: "٬", with: "")
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "٫", with: ".")
            .applyingTransform(.toLatin, reverse: false) ?? string
        if let direct = Double(englishDigits) { return direct }
        let numericCharacters = englishDigits.unicodeScalars.filter {
            CharacterSet(charactersIn: "0123456789.-").contains($0)
        }
        return Double(String(String.UnicodeScalarView(numericCharacters)))
    }

    private static func normalizeRial(_ quote: MarketQuote) -> MarketQuote {
        func toman(_ value: Double?) -> Double? {
            guard let value else { return nil }
            return value > 200_000 ? value / 10 : value
        }
        return MarketQuote(
            price: toman(quote.price) ?? quote.price,
            high: toman(quote.high),
            low: toman(quote.low),
            changePercent: quote.changePercent,
            history: quote.history.compactMap(toman)
        )
    }
}

private enum SpotlightIndexer {
    static func index(snapshots: [MarketAsset: MarketSnapshot]) {
        let items = MarketAsset.allCases.compactMap { asset -> CSSearchableItem? in
            guard let snapshot = snapshots[asset] else { return nil }
            let attributes = CSSearchableItemAttributeSet(contentType: .text)
            attributes.title = asset.displayName
            attributes.contentDescription = appText(
                "نرخ: \(snapshot.price) تومان — تغییر: \(snapshot.changeText)",
                "Rate: \(snapshot.price) toman — change: \(snapshot.changeText)"
            )
            attributes.keywords = [asset.title, asset.displayName, "GoldLens", "TGJU"]
            return CSSearchableItem(
                uniqueIdentifier: "arshia.goldlens.rate.\(asset.rawValue)",
                domainIdentifier: "arshia.goldlens.rates",
                attributeSet: attributes
            )
        }
        CSSearchableIndex.default().indexSearchableItems(items) { _ in }
    }
}

private enum MarketDataError: LocalizedError {
    case unavailable

    var errorDescription: String? {
        switch self {
        case .unavailable:
            "منبع قیمت موقتاً در دسترس نیست."
        }
    }
}

private final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationManager()

    private override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    func requestAuthorization() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
    }

    func canPostAlerts() async -> Bool {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional
    }

    func sendAlert(id: String, title: String, body: String, timeSensitive: Bool) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        // Only has an effect when the Time Sensitive Notifications capability is enabled.
        content.interruptionLevel = timeSensitive ? .timeSensitive : .active
        // Same id => a newer alert replaces the previous one for that asset/rule.
        let request = UNNotificationRequest(identifier: "goldlens.alert.\(id)", content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }

    func sendTestNotification() async -> String {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            let granted = (try? await center.requestAuthorization(options: [.alert, .badge, .sound])) == true
            guard granted else {
                return appText("مجوز اعلان داده نشده است؛ آن را از تنظیمات iPhone فعال کنید.", "Notification permission is off. Enable it in iPhone Settings.")
            }
            return await sendTestNotification()
        }
        let content = UNMutableNotificationContent()
        content.title = appText("آزمایش هشدار بازار", "Market alert test")
        content.body = appText("اعلان‌های اپ با موفقیت آماده هستند.", "App notifications are ready.")
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false))
        do {
            try await center.add(request)
            return appText("اعلان آزمایشی ارسال شد.", "Test notification sent.")
        } catch {
            return appText("ارسال اعلان ناموفق بود.", "Could not send the test notification.")
        }
    }

    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent _: UNNotification,
        withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }
}

@available(iOS 16.1, *)
nonisolated struct MarketLiveActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var price: String
        var change: String
        var updatedAt: Date
    }

    var assetName: String
    var symbol: String
}

@MainActor
private final class MarketLiveActivityManager {
    static let shared = MarketLiveActivityManager()
    private var activity: Activity<MarketLiveActivityAttributes>?

    func update(with snapshot: MarketSnapshot, enabled: Bool) async {
        guard enabled else {
            await end()
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        let state = MarketLiveActivityAttributes.ContentState(price: snapshot.price, change: snapshot.changeText, updatedAt: .now)
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(900))

        // Re-use an activity that survived an app relaunch instead of stacking duplicates.
        if activity == nil {
            activity = Activity<MarketLiveActivityAttributes>.activities.first
        }
        if let activity, activity.activityState == .active {
            await activity.update(content)
        } else {
            let attributes = MarketLiveActivityAttributes(assetName: snapshot.localizedName, symbol: snapshot.icon)
            activity = try? Activity.request(attributes: attributes, content: content, pushType: nil)
        }
    }

    func end() async {
        for running in Activity<MarketLiveActivityAttributes>.activities {
            await running.end(nil, dismissalPolicy: .immediate)
        }
        activity = nil
    }
}

private enum MarketNumberFormatter {
    private static func formatter(maximumFractionDigits: Int = 0) -> NumberFormatter {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: appUsesEnglish ? "en_US_POSIX" : "fa_IR")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSize = 3
        formatter.maximumFractionDigits = maximumFractionDigits
        return formatter
    }

    static func toman(_ value: Double) -> String {
        formatter().string(from: NSNumber(value: value)) ?? (appUsesEnglish ? "0" : "۰")
    }

    static func percent(_ value: Double) -> String {
        let sign = value >= 0 ? "+" : "−"
        let number = formatter(maximumFractionDigits: 1).string(from: NSNumber(value: abs(value))) ?? "0"
        return appUsesEnglish ? "\(sign)\(number)%" : "\(number)٪\(sign)"
    }

    static func decimal(_ value: Double, digits: Int = 1) -> String {
        formatter(maximumFractionDigits: digits).string(from: NSNumber(value: value)) ?? "0"
    }
}

private struct MarketEvent: Identifiable {
    let id = UUID()
    let asset: MarketAsset?
    let title: String
    let date: Date
    let icon: String
    let tint: Color
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
    }
}
