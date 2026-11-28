//
//  ContributionCalculator.swift
//  Bittern
//

import Foundation

/// Pure contribution math. Terminology follows CONTEXT.md: the Contribution
/// Amount is a budget ceiling (`Σ spend ≤ amount`), Optimal Share Search
/// jointly chooses whole-share counts and fractional water-filled spends to
/// minimize post-contribution weighted RMS drift plus a cash-deployment
/// penalty, and whatever stays unspent is Residual Cash.
enum ContributionCalculator {
    struct ElectedHoldingInput {
        let id: String
        let marketValue: Double
        let price: Double
        /// Shares-denominated holdings buy whole shares; token-denominated
        /// holdings (crypto) buy exact dollar amounts.
        let usesWholeShares: Bool
        /// 0–100 scale, as entered by the user.
        let targetPercent: Double
        let currencyCode: String
    }

    struct HoldingOutcome {
        let id: String
        /// Whole shares to order; nil for token-denominated holdings.
        let shareOrder: Int?
        let actualSpend: Double
        /// 0–1 fraction of the elected holdings' combined post-purchase value.
        /// Residual Cash is excluded from the denominator (see CONTEXT.md).
        let postContributionPercent: Double
    }

    struct Outcome {
        let holdings: [HoldingOutcome]
        let investedAmount: Double
        let residualCash: Double
        /// True when the safety node cap stopped the search before it could
        /// prove the returned incumbent is optimal.
        let isEstimated: Bool
    }

    /// Targets must total exactly 100%; the tolerance only absorbs binary
    /// floating-point error in sums of user-entered decimals.
    static let targetSumTolerance = 1e-6

    /// Weight λ on unspent cash in `weightedRMSDrift(s) + λ · (budget − spend)`.
    /// Chosen to favor deploying regular contributions while protecting small-
    /// weight holdings from distortion. Because the budget only enters as a
    /// constant offset, the ranking of candidate orders is independent of the
    /// budget ceiling (budget consistency).
    static let residualCashWeight = 1.5

    static func calculate(
        elected: [ElectedHoldingInput],
        contributionAmount: Double
    ) -> Outcome? {
        guard contributionAmount.isFinite,
              contributionAmount > 0,
              !elected.isEmpty,
              // The portfolio pool is a sum, so it needs one currency.
              Set(elected.map(\.currencyCode)).count == 1
        else {
            return nil
        }

        for input in elected {
            guard input.price > 0,
                  input.price.isFinite,
                  input.marketValue >= 0,
                  input.marketValue.isFinite,
                  input.targetPercent >= 0,
                  input.targetPercent.isFinite
            else {
                return nil
            }
        }

        let targetSum = elected.reduce(0) { $0 + $1.targetPercent }
        guard abs(targetSum - 100) <= targetSumTolerance else { return nil }

        let weights = elected.map { $0.targetPercent / 100 }
        let values = elected.map(\.marketValue)
        let prices = elected.map(\.price)
        let usesWholeShares = elected.map(\.usesWholeShares)

        var search = ContributionSearch(
            values: values,
            weights: weights,
            prices: prices,
            usesWholeShares: usesWholeShares,
            budget: contributionAmount,
            residualCashWeight: residualCashWeight
        )
        let searchResult = search.run()

        let spends = searchResult.spends
        let shareOrders = searchResult.shareOrders
        let investedAmount = spends.reduce(0, +)
        let postTotal = elected.enumerated().reduce(0.0) { total, item in
            total + item.element.marketValue + spends[item.offset]
        }

        let outcomes = elected.enumerated().map { index, input in
            HoldingOutcome(
                id: input.id,
                shareOrder: shareOrders[index],
                actualSpend: spends[index],
                postContributionPercent: postTotal > 0
                    ? (input.marketValue + spends[index]) / postTotal
                    : 0
            )
        }

        return Outcome(
            holdings: outcomes,
            investedAmount: investedAmount,
            residualCash: max(0, contributionAmount - investedAmount),
            isEstimated: searchResult.isEstimated
        )
    }

    /// Weighted RMS dollar drift of a post-contribution portfolio against its
    /// target weights: `√(Σ_{w_i > 0} ((v_i − w_i · P)² / w_i))`.
    static func weightedRMSDrift(postValues: [Double], weights: [Double]) -> Double {
        let total = postValues.reduce(0, +)
        guard total > 0 else { return 0 }
        var sum = 0.0
        for index in postValues.indices where weights[index] > 0 {
            let diff = postValues[index] - weights[index] * total
            sum += (diff * diff) / weights[index]
        }
        return sum.squareRoot()
    }
}

/// Optimal Share Search: branch-and-bound over whole-share counts, jointly
/// solving fractional holdings by water-filling at each leaf.
///
/// Objective: `weightedRMSDrift(V + s) + λ · (budget − Σ s)` (ties break toward
/// higher spend, then deterministically by share counts). Pruning uses the
/// exact continuous water-filling relaxation on the remaining spendable
/// holdings, which is convex in each share count so outward walks can stop as
/// soon as either side exceeds the incumbent.
private struct ContributionSearch {
    private static let moneyEpsilon = 1e-6
    private static let ratioEpsilon = 1e-12
    /// Backstop for adversarial inputs. Typical portfolios explore fewer than
    /// a few dozen nodes; hitting the cap returns the incumbent as estimated.
    private static let nodeCap = 200_000

    private let values: [Double]
    private let weights: [Double]
    private let prices: [Double]
    private let usesWholeShares: [Bool]
    private let budget: Double
    private let lambda: Double
    private let zeroTargetValue: Double

    /// Positive-weight whole-share indices, ordered by price descending so the
    /// most budget-constraining decisions branch first.
    private let wholeIndices: [Int]
    /// Positive-weight fractional (token-denominated) indices.
    private let fractionalIndices: [Int]
    private let allFractional: Bool

    private var bestObjective = Double.infinity
    private var bestSpend = 0.0
    private var bestCounts: [Int]
    private var bestSpends: [Double]
    private var nodesVisited = 0
    private var didReachNodeCap = false

    struct Result {
        let shareOrders: [Int?]
        let spends: [Double]
        let isEstimated: Bool
    }

    init(
        values: [Double],
        weights: [Double],
        prices: [Double],
        usesWholeShares: [Bool],
        budget: Double,
        residualCashWeight: Double
    ) {
        self.values = values
        self.weights = weights
        self.prices = prices
        self.usesWholeShares = usesWholeShares
        self.budget = budget
        self.lambda = residualCashWeight

        var zeroValue = 0.0
        var whole: [Int] = []
        var fractional: [Int] = []
        for index in values.indices {
            if weights[index] <= 0 {
                zeroValue += values[index]
            } else if usesWholeShares[index] {
                whole.append(index)
            } else {
                fractional.append(index)
            }
        }
        zeroTargetValue = zeroValue
        wholeIndices = whole.sorted { lhs, rhs in
            prices[lhs] == prices[rhs] ? lhs < rhs : prices[lhs] > prices[rhs]
        }
        fractionalIndices = fractional
        allFractional = whole.isEmpty

        bestCounts = [Int](repeating: 0, count: values.count)
        bestSpends = [Double](repeating: 0, count: values.count)
    }

    mutating func run() -> Result {
        seedIncumbent()

        if !wholeIndices.isEmpty {
            var counts = [Int](repeating: 0, count: values.count)
            var post = values
            search(depth: 0, counts: &counts, post: &post, spendSoFar: 0, remaining: budget)
        }

        let shareOrders: [Int?] = values.indices.map { index in
            usesWholeShares[index] ? bestCounts[index] : nil
        }
        return Result(
            shareOrders: shareOrders,
            spends: bestSpends,
            isEstimated: didReachNodeCap
        )
    }

    /// Seeds the incumbent with the zero-share plan and a water-filling +
    /// greedy-refinement plan, so even a node-cap exit returns a strong plan.
    private mutating func seedIncumbent() {
        let zeroCounts = [Int](repeating: 0, count: values.count)
        considerLeaf(counts: zeroCounts, post: values, spendSoFar: 0, remaining: budget)

        guard !wholeIndices.isEmpty else { return }

        let allSpendable = wholeIndices + fractionalIndices
        let (_, rootWaterLevel) = continuousRelaxation(
            post: values,
            available: allSpendable,
            spendSoFar: 0,
            remaining: budget
        )

        var counts = zeroCounts
        var post = values
        var spendSoFar = 0.0
        var remaining = budget

        for index in wholeIndices {
            let idealBuy = max(0, rootWaterLevel * weights[index] - values[index])
            let count = min(
                Self.wholeShareFloor(remaining / prices[index]),
                Self.wholeShareFloor(idealBuy / prices[index])
            )
            if count > 0 {
                let spend = Double(count) * prices[index]
                counts[index] = count
                post[index] = values[index] + spend
                spendSoFar += spend
                remaining -= spend
            }
        }

        considerLeaf(counts: counts, post: post, spendSoFar: spendSoFar, remaining: remaining)

        // Greedy one-share hill climb to tighten the initial incumbent.
        let maxSteps = wholeIndices.count * 2
        for _ in 0..<maxSteps {
            let currentObjective = evaluateLeaf(
                post: post,
                spendSoFar: spendSoFar,
                remaining: remaining
            ).objective

            var bestNextIndex: Int?
            var bestNextObjective = currentObjective

            for index in wholeIndices where prices[index] <= remaining + 1e-9 {
                let price = prices[index]
                post[index] += price
                let candidate = evaluateLeaf(
                    post: post,
                    spendSoFar: spendSoFar + price,
                    remaining: remaining - price
                ).objective
                post[index] -= price

                if candidate < bestNextObjective - Self.moneyEpsilon {
                    bestNextObjective = candidate
                    bestNextIndex = index
                }
            }

            guard let chosen = bestNextIndex else { break }
            counts[chosen] += 1
            post[chosen] += prices[chosen]
            spendSoFar += prices[chosen]
            remaining -= prices[chosen]
            considerLeaf(counts: counts, post: post, spendSoFar: spendSoFar, remaining: remaining)
        }
    }

    private mutating func search(
        depth: Int,
        counts: inout [Int],
        post: inout [Double],
        spendSoFar: Double,
        remaining: Double
    ) {
        if nodesVisited >= Self.nodeCap {
            didReachNodeCap = true
            return
        }
        nodesVisited += 1

        if depth == wholeIndices.count {
            considerLeaf(counts: counts, post: post, spendSoFar: spendSoFar, remaining: remaining)
            return
        }

        let available = Array(wholeIndices[depth...]) + fractionalIndices
        let (lowerBound, waterLevel) = continuousRelaxation(
            post: post,
            available: available,
            spendSoFar: spendSoFar,
            remaining: remaining
        )
        if lowerBound > bestObjective + Self.moneyEpsilon {
            return
        }

        let slot = wholeIndices[depth]
        let price = prices[slot]
        let maxAffordable = Self.wholeShareFloor(remaining / price)
        let idealBuy = max(0, waterLevel * weights[slot] - post[slot])
        let floorCount = min(maxAffordable, Self.wholeShareFloor(idealBuy / price))

        let childAvailable = Array(wholeIndices[(depth + 1)...]) + fractionalIndices
        var below = floorCount
        var above = floorCount + 1

        // Because the continuous relaxation is convex in this slot's share
        // count around `idealBuy / price`, the first pruned count on either
        // side prunes every further count on that side.
        while below >= 0 || above <= maxAffordable {
            let pickBelow: Bool
            if below >= 0,
               above > maxAffordable
                || abs(Double(below) * price - idealBuy) <= abs(Double(above) * price - idealBuy) {
                pickBelow = true
            } else {
                pickBelow = false
            }

            let count = pickBelow ? below : above
            let spend = Double(count) * price
            counts[slot] = count
            post[slot] = values[slot] + spend

            let childLowerBound = continuousRelaxation(
                post: post,
                available: childAvailable,
                spendSoFar: spendSoFar + spend,
                remaining: remaining - spend
            ).objective

            if childLowerBound > bestObjective + Self.moneyEpsilon {
                if pickBelow {
                    below = -1
                } else {
                    above = maxAffordable + 1
                }
            } else {
                if pickBelow {
                    below -= 1
                } else {
                    above += 1
                }
                search(
                    depth: depth + 1,
                    counts: &counts,
                    post: &post,
                    spendSoFar: spendSoFar + spend,
                    remaining: remaining - spend
                )
                if didReachNodeCap { break }
            }
        }

        counts[slot] = 0
        post[slot] = values[slot]
    }

    private mutating func considerLeaf(
        counts: [Int],
        post: [Double],
        spendSoFar: Double,
        remaining: Double
    ) {
        let leaf = evaluateLeaf(post: post, spendSoFar: spendSoFar, remaining: remaining)
        let improved = leaf.objective < bestObjective - Self.moneyEpsilon
        let tiedObjective = abs(leaf.objective - bestObjective) <= Self.moneyEpsilon
        let fuller = tiedObjective && leaf.totalSpend > bestSpend + Self.moneyEpsilon
        let tiedSpend = tiedObjective && abs(leaf.totalSpend - bestSpend) <= Self.moneyEpsilon
        let preferredTie = tiedSpend && Self.isPreferredTie(counts, over: bestCounts)
        if improved || fuller || preferredTie {
            bestObjective = min(bestObjective, leaf.objective)
            bestSpend = improved ? leaf.totalSpend : max(bestSpend, leaf.totalSpend)
            bestCounts = counts
            bestSpends = leaf.spends
        }
    }

    /// Budget-independent tie-breaker when two plans have identical objective
    /// and spend, so search order (which depends on the budget ceiling) cannot
    /// change the winning orders.
    private static func isPreferredTie(_ candidate: [Int], over incumbent: [Int]) -> Bool {
        for index in candidate.indices where candidate[index] != incumbent[index] {
            return candidate[index] > incumbent[index]
        }
        return false
    }

    private func evaluateLeaf(
        post: [Double],
        spendSoFar: Double,
        remaining: Double
    ) -> (objective: Double, totalSpend: Double, spends: [Double]) {
        let fractionalSpends = waterFillFractional(post: post, remaining: remaining)
        var finalPost = post
        var spends = [Double](repeating: 0, count: values.count)
        var totalSpend = spendSoFar

        for index in values.indices {
            if usesWholeShares[index] {
                spends[index] = post[index] - values[index]
            } else {
                let added = fractionalSpends[index]
                spends[index] = added
                finalPost[index] += added
                totalSpend += added
            }
        }

        let drift = ContributionCalculator.weightedRMSDrift(postValues: finalPost, weights: weights)
        let objective = drift + lambda * (budget - totalSpend)
        return (objective, totalSpend, spends)
    }

    /// Water-fills fractional holdings within `remaining`. When whole-share
    /// holdings are also present, fractional holdings stop at their exact
    /// post-contribution target weight rather than absorbing leftover whole-
    /// share cash past target; when every active holding is fractional, the
    /// full remaining budget is water-filled.
    private func waterFillFractional(post: [Double], remaining: Double) -> [Double] {
        var result = [Double](repeating: 0, count: values.count)
        guard !fractionalIndices.isEmpty, remaining > Self.ratioEpsilon else {
            return result
        }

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
                guard candidateTotal > baseTotal + Self.ratioEpsilon else { continue }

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

        guard totalToSpend > Self.ratioEpsilon else { return result }

        var weightSum = 0.0
        var valueSum = 0.0
        var waterLevel = 0.0
        for (offset, index) in sorted.enumerated() {
            weightSum += weights[index]
            valueSum += post[index]
            let candidateLevel = (valueSum + totalToSpend) / weightSum
            if offset + 1 == sorted.count
                || candidateLevel <= post[sorted[offset + 1]] / weights[sorted[offset + 1]] + Self.ratioEpsilon {
                waterLevel = candidateLevel
                break
            }
        }

        for index in sorted {
            result[index] = max(0, waterLevel * weights[index] - post[index])
        }
        return result
    }

    /// Admissible lower bound on the objective over all completions from this
    /// node: relaxes every remaining spendable holding to continuous dollars
    /// and solves the piecewise-convex water-filling problem in closed form.
    /// Also returns the minimizing water level to center outward branching.
    private func continuousRelaxation(
        post: [Double],
        available: [Int],
        spendSoFar: Double,
        remaining: Double
    ) -> (objective: Double, waterLevel: Double) {
        let baseTotal = post.reduce(0, +)
        var bestObjective = ContributionCalculator.weightedRMSDrift(postValues: post, weights: weights)
            + lambda * (budget - spendSoFar)
        var bestWaterLevel = 0.0

        guard !available.isEmpty, remaining > Self.ratioEpsilon else {
            return (bestObjective, bestWaterLevel)
        }

        let sorted = available.sorted { post[$0] / weights[$0] < post[$1] / weights[$1] }

        var baseErrors = [Double](repeating: 0, count: values.count)
        var totalBaseSquared = 0.0
        for index in values.indices where weights[index] > 0 {
            let diff = post[index] - weights[index] * baseTotal
            baseErrors[index] = diff
            totalBaseSquared += (diff * diff) / weights[index]
        }

        var weightSum = 0.0
        var valueSum = 0.0
        var activeBaseSquared = 0.0

        for (offset, index) in sorted.enumerated() {
            weightSum += weights[index]
            valueSum += post[index]
            let diff = baseErrors[index]
            activeBaseSquared += (diff * diff) / weights[index]

            let lowRaw = (post[index] / weights[index]) * weightSum - valueSum
            if lowRaw > remaining + 1e-9 { break }

            let highRaw: Double = if offset + 1 == sorted.count {
                remaining
            } else {
                (post[sorted[offset + 1]] / weights[sorted[offset + 1]]) * weightSum - valueSum
            }
            if highRaw < lowRaw - 1e-9 { continue }

            let low = max(0, min(remaining, lowRaw))
            let high = max(low, min(remaining, highRaw))

            let groupDiff = valueSum - weightSum * baseTotal
            let otherSquared = max(0, totalBaseSquared - activeBaseSquared)
            let c = (groupDiff * groupDiff) / weightSum + otherSquared

            if 1 - weightSum <= Self.ratioEpsilon {
                let candidate = max(0, c).squareRoot() + lambda * (budget - spendSoFar - high)
                if candidate < bestObjective {
                    bestObjective = candidate
                    bestWaterLevel = (valueSum + high) / weightSum
                }
                continue
            }

            let a = (1 - weightSum) / weightSum
            let b = (2 * groupDiff) / weightSum + 2 * zeroTargetValue

            let evaluate = { (x: Double) in
                let squared = max(0, a * x * x + b * x + c)
                let candidate = squared.squareRoot() + lambda * (budget - spendSoFar - x)
                if candidate < bestObjective {
                    bestObjective = candidate
                    bestWaterLevel = (valueSum + x) / weightSum
                }
            }

            evaluate(low)
            evaluate(high)

            if a > lambda * lambda + Self.ratioEpsilon {
                let vertex = -b / (2 * a)
                let minSquared = max(0, c - (b * b) / (4 * a))
                let stationary = vertex + lambda * (minSquared / (a * (a - lambda * lambda))).squareRoot()
                if stationary > low && stationary < high {
                    evaluate(stationary)
                }
            }
        }

        return (bestObjective, bestWaterLevel)
    }

    private static func wholeShareFloor(_ ratio: Double) -> Int {
        let floored = (ratio + 1e-9).rounded(.down)
        guard floored.isFinite, floored > 0 else { return 0 }
        guard floored < Double(Int.max) else { return Int.max }
        return Int(floored)
    }
}
