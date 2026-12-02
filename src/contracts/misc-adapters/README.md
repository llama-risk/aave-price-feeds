# Misc Adapters

Specialized price adapters for unique use cases that don't fit the standard LST or stablecoin patterns.

| Adapter                                                                            | Purpose                               | Price Source                               |
| ---------------------------------------------------------------------------------- | ------------------------------------- | ------------------------------------------ |
| [`DiscountedMKRSKYAdapter`](./DiscountedMKRSKYAdapter.sol)                         | MKR price during SKY migration        | SKY/USD × exchangeRate × (1 - discount)    |
| [`EURPriceCapAdapterStable`](./EURPriceCapAdapterStable.sol)                       | EUR-pegged stablecoins with ratio cap | Asset/EUR feed with configurable cap ratio |
| [`EquityMultiplierAdapter`](./EquityMultiplierAdapter.sol)                         | Tokenized equities (Aave v4)          | Share-only feed × accepted multiplier      |
| [`FixedPriceAdapter`](./FixedPriceAdapter.sol)                                     | Hardcoded updatable price             | Admin-set fixed value                      |
| [`OneUSDFixedAdapter`](./OneUSDFixedAdapter.sol)                                   | Always returns $1.00                  | Constant 1e8                               |
| [`RepFixedPriceAdapter`](./RepFixedPriceAdapter.sol)                               | REP token fixed price                 | Constant value                             |
| [`StETHtoETHSynchronicityPriceAdapter`](./StETHtoETHSynchronicityPriceAdapter.sol) | stETH/ETH 1:1 peg                     | Constant 1e18                              |

## DiscountedMKRSKYAdapter

Calculates MKR price based on SKY price with dynamic discount from MkrSky migration contract.

```text
MKR_price = SKY_price × EXCHANGE_RATE × (1 - discount)
```

- `EXCHANGE_RATE`: 24000 (1 MKR = 24000 SKY), cached from MkrSky contract
- `discount`: Dynamic fee from MkrSky contract (1e18 = 100%)

## EURPriceCapAdapterStable

For EUR-pegged stablecoins (e.g., agEUR). Uses ratio cap relative to EUR/USD price:

```text
maxPrice = EUR_USD_price × priceCapRatio
if (assetPrice > maxPrice) return maxPrice
```

## EquityMultiplierAdapter

Prices a tokenized stock for Aave v4 as the Chainlink share-only price times A, the accepted issuer multiplier.

```text
price = share_price × A / 1e18
```

The issuer's multiplier m (dividends reinvested, splits) is read through an `IIssuerModule` fixed at deploy. [`CoinbaseB20IssuerModule`](./CoinbaseB20IssuerModule.sol) wraps Coinbase's B20 oracle registry (m and the pause flag) and the token's scheduled update (staged m) on Base. A new issuer needs only a new module.

m becomes A in three ways only. Any other change in m stays out of the price.

| Path     | Condition                                                                                                             | Triggered by                                                     |
| -------- | --------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------- |
| Dividend | Gate open, issuer flag off, not holding, `A < m ≤ A × (1 + step)`                                                     | Adapter agent opens the gate; `closeGate()` saves A = m          |
| Split    | Hold scheduled, release time passed, issuer flag off, `m = A × k` within 1 bp, new price within 15% of the held price | Adapter agent schedules; anyone calls `release()`                |
| Override | Issuer readable                                                                                                       | Council calls `overrideRelease()`: A = m, ends any hold and gate |

While a hold is in force the price is the held share price × A, whatever the live share price and m. The held share price is the share feed round in effect at the hold start: the read walks back at most 64 rounds within a phase, and `snapshotHold(roundIdHint)` caches it (anyone, hint 0 walks, a non-zero hint is checked in O(1)). Anyone can also start an immediate hold with `hold()` while the issuer flag is on (k = 1, so a changed m then needs the Council).

**Bounds**

- Dividend step: `0 < step ≤ MAX_STEP`, `MAX_STEP` per asset at deploy, at most 1% (`MAX_STEP_CEILING`), 0 for non-payers
- Gate: expires within 7 days, one at a time, 20 days between openings (Council exempt). Before expiry only the agent closes it, after expiry anyone
- Hold: starts at least 24 h ahead for the agent (any time from now for the Council), release allowed from `releaseAfter ≤ at + 4 days`, lapses for reads 4 days after the start; the record stays until `release()`, `cancelHold()` or `overrideRelease()`

**Access** (Aave v4 `AccessManager`, OZ `AccessManaged`)

- Agent role: `openGate`, `closeGate` (before expiry), `scheduleHold`; the Council also holds it
- Council role: `cancelHold`, `overrideRelease`. The Council is the caller that can call `cancelHold` immediately
- Anyone: `hold`, `release`, `snapshotHold`, `closeGate` at or after expiry
- Unmapped selectors default to the AccessManager admin role, so the adapter fails closed until governance runs `setTargetFunctionRole` for both roles (execution delay 0)

**Failure behaviour**

- Share feed reverts: the read reverts. Share price ≤ 0: reverts `InvalidSharePrice`
- Issuer module reverts, or m = 0: the read keeps share × A; `release()` and `overrideRelease()` revert `IssuerUnreadable`
- Held share price not found within 64 rounds or across a phase: the held read reverts `HeldShareUnavailable` until someone calls `snapshotHold` with a round hint
- `decimals()` are the share feed's; there is no `latestRoundData()`

## FixedPriceAdapter

Returns a fixed price that can be updated by pool admin. Used for assets without reliable oracle feeds.

## OneUSDFixedAdapter

Immutable adapter returning exactly $1.00 (1e8 with 8 decimals). Implements `latestRoundData()` for Chainlink compatibility.

## RepFixedPriceAdapter

Returns a fixed REP/ETH price based on historical average. Used for legacy REP token pricing.

## StETHtoETHSynchronicityPriceAdapter

Returns constant 1:1 price for stETH/ETH pair (1e18). Used when stETH is assumed to be pegged to ETH.
