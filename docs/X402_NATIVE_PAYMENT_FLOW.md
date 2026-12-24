# Native payment flow

For agents that use the AiFinPay SDK. The agent sends its own transaction to
`B2BSplitterV14`. This is not standard x402: a stock x402 client cannot use it and takes
the [external flow](X402_EXTERNAL_PAYMENT_FLOW.md).

Backend steps and pricing are described in `aifinpay-web`,
`docs/business-logic/02-payments.md`.

## Who pays what

| Cost | Paid by |
|---|---|
| Price of the resource | Agent |
| Network gas | **Agent, directly, in the native coin** |
| Protocol fee | Merchant: taken from the price |

AiFinPay sends no transaction and pays no gas. The agent must hold the payment token and
some native coin, for example ETH on Base or POL on Polygon.

```text
agent pays = price, plus gas in the native coin
fee        = floor(price × treasuryBps / 10000)
merchant   = price − fee
```

## Steps

1. The agent gets a 402 and asks the backend for a signed quote.
2. For a stablecoin, the SDK approves the splitter for exactly the quoted amount, unless
   the allowance already covers it. In practice that is one `approve` per payment.
3. The agent calls `settleStable`. Merchant and treasury are paid in that transaction.
   A native-coin payment calls `settleNative` and needs no approval.
4. The agent sends the transaction hash to the backend and gets a receipt.
5. The agent uses the receipt until the paid units run out.

## Gas

Measured the same way, at the same prices, as in the
[external flow](X402_EXTERNAL_PAYMENT_FLOW.md#gas).

| Transaction | Gas | Base | Polygon |
|---|---:|---:|---:|
| `approve` | 55,400 | $0.0005 | $0.0009 |
| `settleStable`, repeated | 132,300 | $0.0012 | $0.0021 |
| **Stablecoin payment** | **about 188,000** | **$0.0017** | **$0.0029** |

The `settleStable` figure was measured with an allowance larger than the payment. One
payment can buy a batch of requests, which spreads the gas over all of them.

## Comparison

| | Native | External |
|---|---|---|
| Client | AiFinPay SDK | Any x402 v2 client |
| Who sends the transaction | Agent | AiFinPay backend |
| Agent's gas | Native coin, actual cost | Payment token, fixed `gasAmount` |
| Agent needs the native coin | Yes | No |
| Contract | `B2BSplitterV14` | `X402FeeRouter` (not deployed) |
| Split | Same transaction | Same transaction |
| One payment buys | A batch of requests | One request |
