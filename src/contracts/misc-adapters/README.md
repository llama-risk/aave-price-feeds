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

Prices a tokenized equity for Aave v4 as the Chainlink share-only price times A, the accepted issuer multiplier.

```text
price = share_price × A
```

The issuer's multiplier m is read through an `IIssuerModule` ([`CoinbaseB20IssuerModule`](./CoinbaseB20IssuerModule.sol) on Base). m becomes A only:

- inside a dividend gate the adapter agent opens: `A < m ≤ A × (1 + step)`, step ≤ 1%, one gate per 20 days. The gate prices m until someone closes it;
- through `release()` of a split hold the adapter agent schedules up to 3 days ahead: issuer flag off, m between `A × k` (1 bp below) and the open gate's step above it, price within 15% of the held price. A split with k within 30% of 1 needs the Council;
- by a Council `overrideRelease()`.

During a hold the price is the held share price × A, until it is released, cancelled or overridden. The adapter agent or the Council can start a hold, or bring a scheduled one forward, with `hold()` while the issuer flag is on or m is outside `[A, A × (1 + MAX_STEP)]`. A gate can open while a hold is scheduled, not once it is in force, and stays open until the release takes its step. Each action has a `check` view that reverts as the action would, for the agents. Access goes through the Aave v4 AccessManager.

## FixedPriceAdapter

Returns a fixed price that can be updated by pool admin. Used for assets without reliable oracle feeds.

## OneUSDFixedAdapter

Immutable adapter returning exactly $1.00 (1e8 with 8 decimals). Implements `latestRoundData()` for Chainlink compatibility.

## RepFixedPriceAdapter

Returns a fixed REP/ETH price based on historical average. Used for legacy REP token pricing.

## StETHtoETHSynchronicityPriceAdapter

Returns constant 1:1 price for stETH/ETH pair (1e18). Used when stETH is assumed to be pegged to ETH.
