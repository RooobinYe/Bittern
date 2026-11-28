import Foundation
import Testing
@testable import Bittern

@Suite
struct ContributionCalculatorTests {
    private typealias Input = ContributionCalculator.ElectedHoldingInput

    private func input(
        _ id: String,
        value: Double,
        price: Double,
        target: Double,
        wholeShares: Bool = true,
        currency: String = "USD"
    ) -> Input {
        Input(
            id: id,
            marketValue: value,
            price: price,
            usesWholeShares: wholeShares,
            targetPercent: target,
            currencyCode: currency
        )
    }

    @Test func refusesToPoolHoldingsInDifferentCurrencies() {
        #expect(
            ContributionCalculator.calculate(
                elected: [
                    input("A", value: 100, price: 10, target: 50, currency: "USD"),
                    input("B", value: 100, price: 10, target: 50, currency: "CAD")
                ],
                contributionAmount: 100
            ) == nil
        )
    }

    @Test func skipsOverweightHoldingAndFundsUnderweight() throws {
        let outcome = try #require(
            ContributionCalculator.calculate(
                elected: [
                    input("A", value: 600, price: 10, target: 50),
                    input("B", value: 200, price: 10, target: 50)
                ],
                contributionAmount: 200
            )
        )

        #expect(outcome.holdings[0].shareOrder == 0)
        #expect(outcome.holdings[0].actualSpend == 0)
        #expect(outcome.holdings[1].shareOrder == 20)
        #expect(outcome.holdings[1].actualSpend == 200)
        #expect(outcome.residualCash == 0)
    }

    @Test func waterFillsMostUnderweightHoldingsFirst() throws {
        // A is overweight (60% vs 50%). Between B (20% vs 25%) and C (10% vs 25%),
        // water-filling lifts C to match B rather than splitting between them.
        let outcome = try #require(
            ContributionCalculator.calculate(
                elected: [
                    input("A", value: 600, price: 1, target: 50, wholeShares: false),
                    input("B", value: 200, price: 1, target: 25, wholeShares: false),
                    input("C", value: 100, price: 1, target: 25, wholeShares: false)
                ],
                contributionAmount: 100
            )
        )

        #expect(outcome.holdings[0].actualSpend < 1e-6)
        #expect(outcome.holdings[1].actualSpend < 1e-6)
        #expect(abs(outcome.holdings[2].actualSpend - 100) < 1e-6)
        #expect(outcome.residualCash < 1e-6)
    }

    @Test func singleTokenHoldingSpendsFullBudget() throws {
        let outcome = try #require(
            ContributionCalculator.calculate(
                elected: [input("BTC", value: 0, price: 70_000, target: 100, wholeShares: false)],
                contributionAmount: 123.45
            )
        )

        #expect(outcome.holdings[0].shareOrder == nil)
        #expect(abs(outcome.holdings[0].actualSpend - 123.45) < 1e-6)
        #expect(outcome.residualCash < 1e-6)
    }

    @Test func fractionalHoldingDoesNotAbsorbBudgetWhenWholeShareIsUnaffordable() throws {
        let outcome = try #require(
            ContributionCalculator.calculate(
                elected: [
                    input("STOCK", value: 0, price: 1_000, target: 90, wholeShares: true),
                    input("BTC", value: 0, price: 70_000, target: 10, wholeShares: false)
                ],
                contributionAmount: 500
            )
        )

        #expect(outcome.holdings[0].shareOrder == 0)
        #expect(outcome.holdings[1].actualSpend < 1e-6)
        #expect(outcome.investedAmount < 1e-6)
        #expect(abs(outcome.residualCash - 500) < 1e-6)
    }

    @Test func preservesExactOrdersWhenBudgetDropsAboveInvestedAmount() throws {
        let elected = [
            input("SPYM", value: 5_146, price: 85.75, target: 58, wholeShares: true),
            input("QQQM", value: 1_877, price: 250.0, target: 20, wholeShares: true),
            input("VBIL", value: 768, price: 75.76, target: 10, wholeShares: true),
            input("BTC", value: 501, price: 70_000, target: 6, wholeShares: false),
            input("IAUM", value: 473, price: 36.36, target: 6, wholeShares: true)
        ]

        let at500 = try #require(ContributionCalculator.calculate(elected: elected, contributionAmount: 500))
        #expect(at500.investedAmount > 480)
        #expect(at500.investedAmount < 490)
        // BTC aligns to exact 6.0% of the actual post-contribution portfolio.
        #expect(abs(at500.holdings[3].postContributionPercent - 0.06) < 1e-4)

        let at490 = try #require(ContributionCalculator.calculate(elected: elected, contributionAmount: 490))
        #expect(abs(at490.investedAmount - at500.investedAmount) < 1e-6)
        #expect(at490.holdings.map(\.shareOrder) == at500.holdings.map(\.shareOrder))
        #expect(abs(at490.holdings[3].actualSpend - at500.holdings[3].actualSpend) < 1e-6)

        let at460 = try #require(ContributionCalculator.calculate(elected: elected, contributionAmount: 460))
        let at449 = try #require(ContributionCalculator.calculate(elected: elected, contributionAmount: 449))
        #expect(at460.investedAmount < 449)
        #expect(abs(at449.investedAmount - at460.investedAmount) < 1e-6)
        #expect(at449.holdings.map(\.shareOrder) == at460.holdings.map(\.shareOrder))
        #expect(abs(at449.holdings[3].actualSpend - at460.holdings[3].actualSpend) < 1e-6)
    }

    @Test func breaksExactObjectiveAndSpendTiesIndependentlyOfBudget() throws {
        let elected = [
            input("A", value: 30, price: 30, target: 25),
            input("B", value: 90, price: 30, target: 75)
        ]

        let at80 = try #require(ContributionCalculator.calculate(elected: elected, contributionAmount: 80))
        let at61 = try #require(ContributionCalculator.calculate(elected: elected, contributionAmount: 61))
        let at60 = try #require(ContributionCalculator.calculate(elected: elected, contributionAmount: 60))

        #expect(abs(at80.investedAmount - 60) < 1e-6)
        #expect(at61.holdings.map(\.shareOrder) == at80.holdings.map(\.shareOrder))
        #expect(at60.holdings.map(\.shareOrder) == at80.holdings.map(\.shareOrder))
    }

    @Test func deploysIntoOverweightCoreWholeShareWhenUnderweightIsUnaffordable() throws {
        let outcome = try #require(
            ContributionCalculator.calculate(
                elected: [
                    input("A", value: 9_500, price: 100, target: 80),
                    input("B", value: 500, price: 600, target: 20)
                ],
                contributionAmount: 500
            )
        )

        #expect(outcome.holdings[0].shareOrder == 5)
        #expect(outcome.holdings[1].shareOrder == 0)
        #expect(abs(outcome.investedAmount - 500) < 1e-6)
        #expect(outcome.residualCash < 1e-6)
    }

    @Test func unaffordableShareBecomesResidualCash() throws {
        let outcome = try #require(
            ContributionCalculator.calculate(
                elected: [input("A", value: 0, price: 500, target: 100)],
                contributionAmount: 100
            )
        )

        #expect(outcome.holdings[0].shareOrder == 0)
        #expect(outcome.investedAmount == 0)
        #expect(outcome.residualCash == 100)
    }

    @Test func provesOptimalityQuicklyWithPennyStock() throws {
        let outcome = try #require(
            ContributionCalculator.calculate(
                elected: [
                    input("BIG", value: 0, price: 500, target: 50),
                    input("MID", value: 0, price: 100, target: 40),
                    input("PENNY", value: 0, price: 0.10, target: 10)
                ],
                contributionAmount: 2_000
            )
        )

        #expect(!outcome.isEstimated)
        #expect(outcome.holdings[0].shareOrder == 2)
        #expect(outcome.holdings[1].shareOrder == 8)
        #expect(outcome.holdings[2].shareOrder == 2_000)
        #expect(abs(outcome.investedAmount - 2_000) < 1e-6)
    }

    @Test(arguments: [
        (0.0, 100.0), (-5.0, 100.0)
    ])
    func rejectsNonPositiveAmounts(amount: Double, target: Double) {
        #expect(
            ContributionCalculator.calculate(
                elected: [input("A", value: 0, price: 10, target: target)],
                contributionAmount: amount
            ) == nil
        )
    }

    @Test func rejectsTargetsThatDoNotTotal100() {
        #expect(
            ContributionCalculator.calculate(
                elected: [
                    input("A", value: 0, price: 10, target: 50),
                    input("B", value: 0, price: 10, target: 49)
                ],
                contributionAmount: 100
            ) == nil
        )
    }

    @Test func rejectsUnusablePrices() {
        #expect(
            ContributionCalculator.calculate(
                elected: [input("A", value: 0, price: 0, target: 100)],
                contributionAmount: 100
            ) == nil
        )
    }

    /// Random mixed whole-share and fractional portfolios small enough to
    /// enumerate: the search must never overspend, never buy a zero-target
    /// holding, match the brute-force optimum, and satisfy budget consistency.
    @Test func matchesBruteForceAndBudgetConsistencyOnRandomPortfolios() throws {
        var generator = SeededGenerator(seed: 20_261_128)
        let lambda = ContributionCalculator.residualCashWeight

        for _ in 0..<300 {
            let count = Int.random(in: 1...3, using: &generator)
            let cuts = (0..<(count - 1))
                .map { _ in Double(Int.random(in: 0...100, using: &generator)) }
                .sorted()
            let bounds = [0.0] + cuts + [100.0]
            let inputs = (0..<count).map { index in
                input(
                    "H\(index)",
                    value: Double(Int.random(in: 0...2_000, using: &generator)),
                    price: Double(Int.random(in: 2_000...50_000, using: &generator)) / 100,
                    target: bounds[index + 1] - bounds[index],
                    wholeShares: Int.random(in: 0...3, using: &generator) > 0
                )
            }
            let amount = Double(Int.random(in: 10_00...1_200_00, using: &generator)) / 100

            let outcome = try #require(
                ContributionCalculator.calculate(elected: inputs, contributionAmount: amount)
            )

            #expect(!outcome.isEstimated)
            #expect(outcome.investedAmount <= amount + 1e-6)
            #expect(outcome.residualCash >= 0)
            for (input, holding) in zip(inputs, outcome.holdings) where input.targetPercent == 0 {
                #expect(holding.actualSpend == 0, "bought a zero-target holding")
            }

            let weights = inputs.map { $0.targetPercent / 100 }
            let postValues = zip(inputs, outcome.holdings).map { $0.marketValue + $1.actualSpend }
            let actualObjective = ContributionCalculator.weightedRMSDrift(
                postValues: postValues,
                weights: weights
            ) + lambda * (amount - outcome.investedAmount)

            let best = bruteForce(inputs: inputs, budget: amount, lambda: lambda)
            #expect(abs(actualObjective - best.objective) < 1e-4, "inputs=\(inputs) amount=\(amount)")
            #expect(outcome.investedAmount >= best.spend - 1e-4, "inputs=\(inputs) amount=\(amount)")

            if outcome.residualCash > 1 {
                let tighterBudget = (outcome.investedAmount + amount) / 2
                let tighter = try #require(
                    ContributionCalculator.calculate(elected: inputs, contributionAmount: tighterBudget)
                )
                #expect(
                    abs(tighter.investedAmount - outcome.investedAmount) < 1e-4,
                    "budget consistency failed: \(amount) -> \(outcome.investedAmount), \(tighterBudget) -> \(tighter.investedAmount)"
                )
                #expect(tighter.holdings.map(\.shareOrder) == outcome.holdings.map(\.shareOrder))
            }
        }
    }

    private func bruteForce(
        inputs: [Input],
        budget: Double,
        lambda: Double
    ) -> (objective: Double, spend: Double) {
        let weights = inputs.map { $0.targetPercent / 100 }
        let values = inputs.map(\.marketValue)
        let wholeIndices = inputs.indices.filter { inputs[$0].usesWholeShares && weights[$0] > 0 }
        let fractionalIndices = inputs.indices.filter { !inputs[$0].usesWholeShares && weights[$0] > 0 }
        let allFractional = wholeIndices.isEmpty

        var best = (objective: Double.infinity, spend: 0.0)
        var wholeSpends = [Double](repeating: 0, count: inputs.count)

        func waterFillFractional(post: [Double], remaining: Double) -> [Double] {
            var result = [Double](repeating: 0, count: inputs.count)
            guard !fractionalIndices.isEmpty, remaining > 1e-12 else { return result }
            let sorted = fractionalIndices.sorted { post[$0] / weights[$0] < post[$1] / weights[$1] }

            let totalToSpend: Double
            if allFractional {
                totalToSpend = remaining
            } else {
                let baseTotal = post.reduce(0, +)
                var targetSpend = 0.0
                var weightSum = 0.0
                var valueSum = 0.0
                for (offset, index) in sorted.enumerated() {
                    weightSum += weights[index]
                    valueSum += post[index]
                    let candidateTotal = (baseTotal - valueSum) / (1 - weightSum)
                    guard candidateTotal > baseTotal + 1e-12 else { continue }
                    let fillsCurrent = post[index] / weights[index] <= candidateTotal + 1e-9
                    let stopsBeforeNext = offset + 1 == sorted.count
                        || post[sorted[offset + 1]] / weights[sorted[offset + 1]] >= candidateTotal - 1e-9
                    if fillsCurrent && stopsBeforeNext {
                        targetSpend = max(0, candidateTotal - baseTotal)
                        break
                    }
                }
                totalToSpend = min(remaining, targetSpend)
            }
            guard totalToSpend > 1e-12 else { return result }

            var weightSum = 0.0
            var valueSum = 0.0
            var waterLevel = 0.0
            for (offset, index) in sorted.enumerated() {
                weightSum += weights[index]
                valueSum += post[index]
                let candidateLevel = (valueSum + totalToSpend) / weightSum
                if offset + 1 == sorted.count
                    || candidateLevel <= post[sorted[offset + 1]] / weights[sorted[offset + 1]] + 1e-12 {
                    waterLevel = candidateLevel
                    break
                }
            }
            for index in sorted {
                result[index] = max(0, waterLevel * weights[index] - post[index])
            }
            return result
        }

        func visit(_ position: Int, remaining: Double, spendSoFar: Double) {
            guard position < wholeIndices.count else {
                let postBase = zip(values, wholeSpends).map(+)
                let fracSpends = waterFillFractional(post: postBase, remaining: remaining)
                let postFinal = zip(postBase, fracSpends).map(+)
                let totalSpend = spendSoFar + fracSpends.reduce(0, +)
                let objective = ContributionCalculator.weightedRMSDrift(
                    postValues: postFinal,
                    weights: weights
                ) + lambda * (budget - totalSpend)

                if objective < best.objective - 1e-6
                    || (abs(objective - best.objective) <= 1e-6 && totalSpend > best.spend + 1e-6) {
                    best = (min(objective, best.objective), totalSpend)
                }
                return
            }

            let index = wholeIndices[position]
            let price = inputs[index].price
            let limit = Int((remaining / price + 1e-9).rounded(.down))
            for shares in 0...limit {
                let spent = Double(shares) * price
                wholeSpends[index] = spent
                visit(position + 1, remaining: remaining - spent, spendSoFar: spendSoFar + spent)
            }
            wholeSpends[index] = 0
        }

        visit(0, remaining: budget, spendSoFar: 0)
        return best
    }
}
