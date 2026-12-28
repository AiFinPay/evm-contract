# ADR 0001 — A per-merchant receiver contract takes x402 payments

Date: 2026-12-23. Status: superseded by [0004](0004-x402-fee-router.md) on 2026-12-24.

> The two contracts described here were written, audited and removed without a deployment.
> They sent the gas refund to the merchant, so a facilitator run by AiFinPay would have lost money
> on every small payment.

## Context

Standard x402 v2 clients pay with the `exact` scheme: the buyer signs an
EIP-3009 or Permit2 authorization, and a facilitator submits a token transfer to
the seller's `payTo`. `B2BSplitterV14` cannot be that `payTo`:

| x402 `exact` | `B2BSplitterV14` |
|---|---|
| A facilitator sends the transaction | `_verifyQuote` requires `msg.sender == payer` |
| Money arrives as a plain token transfer | The split runs only inside `settleStable` |
| The authorization has a random nonce | The quote must carry the next sequential `payerNonce` |
| The buyer signs the token's authorization only | An operator-signed quote is also required |

A plain transfer to the splitter is worse than a refusal: the tokens arrive, no
split happens, and the contract has no function that can move them out again.

Today `@aifinpay/gate` lets a merchant accept x402 by paying the merchant's
wallet directly. That works, and pays no protocol fee.

## Decision

Do not change `B2BSplitterV14`. Add a small new contract, one instance per
merchant, whose address is the x402 `payTo`. Tokens collect there, and anyone may
call `release(token)`, which sends the fixed shares to the merchant and the
treasury. A CREATE2 factory makes the address known before deployment.

The direct-to-wallet mode stays the default. The receiver is for merchants on the
fee-bearing plan.

## Why a new contract and not a change

- Accepting plain transfers needs the recipient to be identified by address. One
  shared splitter cannot tell which merchant a transfer was for.
- The splitter's guarantee is that a payment is split in the transaction that
  makes it, or reverts. x402 cannot give that, so mixing both would weaken it for
  everyone.
- V14 is deployed and immutable. A change is a new address either way.

## Consequences

- Standard x402 clients can pay a fee-bearing merchant with no AiFinPay SDK.
- The split is no longer atomic with the payment; the merchant is paid on release.
- One more contract to audit, deploy per chain and monitor.
