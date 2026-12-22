//
//  HoldingListRow.swift
//  Bittern
//

import SwiftUI

/// One holding on the dashboard. It takes what it shows rather than the
/// portfolio and the time those come from, so a row nothing changed in isn't
/// drawn again when the others get new prices.
struct HoldingListRow: View {
    /// The extended-hours session under way, and the change in it.
    struct ExtendedHours: Equatable {
        enum Session {
            case preMarket
            case postMarket
            case overnight
        }

        let session: Session
        let change: HoldingExtendedHoursChange

        static func active(in holding: PortfolioHolding, at now: Date) -> ExtendedHours? {
            if let change = holding.activePreMarketChange(at: now) {
                return ExtendedHours(session: .preMarket, change: change)
            }
            if let change = holding.activePostMarketChange(at: now) {
                return ExtendedHours(session: .postMarket, change: change)
            }
            if let change = holding.activeOvernightChange(at: now) {
                return ExtendedHours(session: .overnight, change: change)
            }
            return nil
        }
    }

    private struct ExtendedHoursPresentation {
        let change: HoldingExtendedHoursChange
        let systemImage: String
        let primaryColor: Color
        let secondaryColor: Color
        let accessibilityName: String
    }

    let holding: PortfolioHolding
    /// The holding's share of the shown portfolio as text, when known.
    let allocation: String?
    let extendedHours: ExtendedHours?
    let performanceMode: PerformanceMode
    let isPrivacyEnabled: Bool
    let color: Color

    @ScaledMetric(relativeTo: .title3) private var iconSize: CGFloat = 40
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.priceStatus) private var priceStatus

    private var performanceAmount: Double? {
        holding.performanceAmount(for: performanceMode)
    }

    private var performancePercent: Double? {
        holding.performancePercent(for: performanceMode)
    }

    private var extendedHoursPresentation: ExtendedHoursPresentation? {
        guard let extendedHours else { return nil }
        switch extendedHours.session {
        case .preMarket:
            return ExtendedHoursPresentation(
                change: extendedHours.change,
                systemImage: "sunrise.fill",
                primaryColor: .orange,
                secondaryColor: .yellow,
                accessibilityName: "Pre-market"
            )
        case .postMarket:
            return ExtendedHoursPresentation(
                change: extendedHours.change,
                systemImage: "sunset.fill",
                primaryColor: .indigo,
                secondaryColor: .orange,
                accessibilityName: "Post-market"
            )
        case .overnight:
            return ExtendedHoursPresentation(
                change: extendedHours.change,
                systemImage: "moon.stars.fill",
                primaryColor: .indigo,
                secondaryColor: .yellow,
                accessibilityName: "Overnight"
            )
        }
    }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                accessibilitySizeLayout
            } else {
                standardLayout
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// One figure per line at accessibility text sizes, each with the whole
    /// width, so none is cut off. The logo would only take room from them.
    private var accessibilitySizeLayout: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(holding.symbol)
                .font(.headline)
                .foregroundStyle(BitternTheme.ink)

            Text(marketValueText)
                .font(.keyFigure(.headline))
                .foregroundStyle(priceStatus.figureColor(BitternTheme.ink))
                .accessibilityLabel(priceStatus.accessibilityLabel(for: marketValueText))

            Text(performanceText)
                .font(.keyFigure(.subheadline))
                .foregroundStyle(priceStatus.figureColor(BitternTheme.performanceColor(performanceAmount)))

            if let extendedHoursPresentation {
                extendedHoursPerformanceLabel(extendedHoursPresentation)
            }

            Text(quantityAndAllocationText)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(BitternTheme.secondaryInk)
        }
    }

    private var standardLayout: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 12) {
                HoldingSymbolIcon(
                    symbol: holding.symbol,
                    logoURL: holding.logoURL,
                    color: color,
                    size: iconSize
                )
                .accessibilityHidden(true)

                VStack(spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        HoldingSymbolAndQuantity(
                            symbol: holding.symbol,
                            quantity: quantityText,
                            symbolFont: .headline
                        )

                        Spacer(minLength: 8)

                        Text(marketValueText)
                            .font(.keyFigure(.headline))
                            .foregroundStyle(priceStatus.figureColor(BitternTheme.ink))
                            .accessibilityLabel(priceStatus.accessibilityLabel(for: marketValueText))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(1)
                    }

                    secondaryMetrics
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let extendedHoursPresentation {
                extendedHoursPerformanceLabel(extendedHoursPresentation)
            }
        }
    }

    private var secondaryMetrics: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(allocationText)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(BitternTheme.secondaryInk)
                .lineLimit(1)

            Spacer(minLength: 8)

            Text(performanceText)
                .font(.keyFigure(.subheadline))
                .foregroundStyle(priceStatus.figureColor(BitternTheme.performanceColor(performanceAmount)))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func extendedHoursPerformanceLabel(
        _ presentation: ExtendedHoursPresentation
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: presentation.systemImage)
                .font(.caption)
                .symbolRenderingMode(.palette)
                .foregroundStyle(
                    presentation.primaryColor,
                    presentation.secondaryColor
                )
                .accessibilityHidden(true)

            Text(changeText(amount: presentation.change.amount, percent: presentation.change.percent))
                .font(.keyFigure(.caption))
                .foregroundStyle(
                    priceStatus.figureColor(BitternTheme.performanceColor(presentation.change.amount))
                )
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: false)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(presentation.accessibilityName) \(changeText(amount: presentation.change.amount, percent: presentation.change.percent))"
        )
    }

    private var allocationText: String {
        allocation ?? PortfolioFormat.missing
    }

    /// Nil while values are hidden.
    private var quantityText: String? {
        guard !isPrivacyEnabled else { return nil }
        return PortfolioFormat.quantityWithUnit(holding.quantity, unit: holding.quantityUnit)
    }

    private var quantityAndAllocationText: String {
        guard let quantityText else { return allocationText }
        return "\(allocationText)\(PortfolioFormat.separator)\(quantityText)"
    }

    private var performanceText: String {
        guard let performanceAmount, let performancePercent else { return PortfolioFormat.missing }
        return changeText(amount: performanceAmount, percent: performancePercent)
    }

    private func changeText(amount: Double, percent: Double) -> String {
        if isPrivacyEnabled {
            return PortfolioFormat.hiddenChange(
                amount: amount,
                percent: percent,
                currencyCode: holding.currencyCode
            )
        }

        return "\(PortfolioFormat.money(amount, currencyCode: holding.currencyCode, signed: true)) (\(PortfolioFormat.percent(percent, signed: true)))"
    }

    private var marketValueText: String {
        guard let marketValue = holding.marketValue else { return PortfolioFormat.missing }
        return isPrivacyEnabled
            ? PortfolioFormat.hiddenMoney(currencyCode: holding.currencyCode)
            : PortfolioFormat.wholeMoney(marketValue, currencyCode: holding.currencyCode)
    }
}

/// A holding's symbol with its quantity beside it, as rows show them.
///
/// The quantity sits on the symbol's line, where the row has the most room:
/// only the market value shares it, and the quantity is the one figure with
/// no upper length. A quantity too long even there goes under the symbol
/// rather than being cut off.
struct HoldingSymbolAndQuantity: View {
    let symbol: String
    /// Nil while values are hidden.
    let quantity: String?
    let symbolFont: Font

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                symbolText
                quantityText
            }

            VStack(alignment: .leading, spacing: 2) {
                symbolText
                quantityText
            }
        }
    }

    private var symbolText: some View {
        Text(symbol)
            .font(symbolFont)
            .foregroundStyle(BitternTheme.ink)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    @ViewBuilder
    private var quantityText: some View {
        if let quantity {
            Text(quantity)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(BitternTheme.secondaryInk)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}
