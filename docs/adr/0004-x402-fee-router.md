# ADR 0004 — A fee router settles and splits standard x402 payments

Date: 2026-12-24. Status: accepted for test networks. An external audit and an owner decision
come before any mainnet deployment.

## Context

Standard x402 `exact` clients sign one EIP-3009 transfer to `payTo`. AiFinPay runs the
facilitator, and the agent has to bear every cost inside the one amount it signs. The receiver of
[ADR 0001](0001-x402-split-receiver.md) could not return the gas to the treasury.

## Decision

`X402FeeRouter` and `X402FeeVault`, first written as a demo in `AiFinPay-x402-Facilitator`, move here.
`payTo` is a CREATE2 clone of the vault. Its immutable arguments are the provider, the treasury,
the gas reserve, the rate (at most 5%), `gasAmount` and a policy id, so signing `payTo` signs the terms. No owner,
pause, upgrade or allowance exists. The [payment flow](../X402_EXTERNAL_PAYMENT_FLOW.md) has
the amounts and the gas.

Three behaviours were changed in the move:

| Case | Demo | Now |
|---|---|---|
| Someone submits the signature to the token before us | `settle` reverted at our cost; a second transaction had to sweep | `settle` sweeps the vault itself |
| Money is in the vault and the token refuses one recipient | Neither side was paid | The other side is paid; the refused share is recorded and paid by a later `sweep` |
| A non-zero rate rounds to no fee | Only the backend refused it | `settle` reverts too |

## Gas supply (added 2026-12-24)

| Contract | Holds | Money leaves |
|---|---|---|
| `GasReserve` | `gasAmount` of every payment, in tokens | only by its owner's `withdraw` |
| `GasTank` | native coin put in by the admins | `refill()`, by anyone, only to the relayer, up to a target and a daily limit; or its owner's `withdraw` |

Nothing swaps one into the other. That would need a DEX, an oracle and a wider audit, so admins do it by hand.
Both have a two-step owner, meant to be a Safe. A stolen relayer key costs the relayer's balance and one daily
limit per UTC day until the owner sets the limit to zero. Around midnight UTC two limits can leave in a short time.

## Rules for readers of the events

- Only `Settled` proves one payment. `Swept` never does: it may cover several transfers, or
  only dust left by a payer who had cancelled the authorization.
- `GasCollected` states what reached the gas reserve, when it did. A share the token refused is reported
  only once it is paid. `gasAmount` in `Swept` is the split, not the arrival.
- Check the token in `Settled` and `GasCollected`. Anyone can run the router with a token of their own.
- `PayoutDeferred` means a share is waiting in the vault. `providerOwed`, `treasuryOwed` and
  `reserveOwed` hold it.

## Accepted limits

- `settle` stays strict: with a blocked recipient it reverts and the payer is not charged.
- `sweep` allows a zero fee, so that dust cannot stick in a vault. Money sent to a vault without
  `settle` is split as one amount, with one `gasAmount`.
- If an issuer destroys a vault's balance, owed shares are paid from what is left, the
  provider first.
- A merchant's wallet is part of the address. A new wallet means a new `payTo`.
- Only EIP-3009 tokens. No fee-on-transfer or rebasing tokens.

## Consequences

- One router per network and one small clone per set of terms, deployed by its first payment.
- `aifinpay-web/backend` is the only code that builds terms. It must use the router ABI from here.
