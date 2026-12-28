# ADR 0002 — Splitter V15 replaces V14 rather than patching it

Date: 2026-12-23. Status: proposed; needs contract owner and security review.

## Context

The audit of 2026-12-22 found no way for an outsider to take funds from
`B2BSplitterV14`. It did find limits that only contract code can remove. V14 is
not upgradeable, so they are collected here for one successor instead of being
fixed one at a time.

## Decision

Leave V14 unchanged and in service. If a successor is built, it covers these
points; none of them alone justifies a redeployment.

| Limit in V14 | Why it matters | V15 |
|---|---|---|
| `payerNonce` is sequential | A wallet has one payable quote per chain. Of two issued together, the second reverts `InvalidNonce` | Unordered nonces, one bit per nonce, so quotes settle in any order |
| No way out for tokens sent directly | An ERC-20 transferred to the contract is locked for good | Rescue restricted to balances the contract never owes, with an event |
| Native payouts are pushed | A recipient that rejects the native coin reverts the payment. If that is the treasury, every fee-bearing native payment stops | On failure, credit the amount for later withdrawal |
| The fee is not in the signed quote | An admin can change a route's fee between signing and settlement, and the payer cannot tell | `treasuryBps` and `ipCreatorBps` in the EIP-712 `Quote`, checked against the profile |
| Only the payer may submit | The payer must hold gas | Settlement by a third party with an EIP-3009 or Permit2 authorization bound to the quote hash |
| Quotes are recovered with ECDSA only | A contract cannot be the signer | ERC-1271 for the signer; smart-wallet payers already work as `msg.sender` |
| `consumedNonce` repeats `payerNonce` | An extra storage write per payment | Removed |
| `recovered == address(0)` is unreachable | OpenZeppelin reverts first | Removed |
| `Profiles` and `TokenList` accept a zero admin | A mistyped deployment is ungovernable | Constructor checks |
| Constructor allows admin = pauser | `grantRole` forbids the same pair | One rule in both places |

V15 is **not** the route to standard x402 compatibility: a V15 payment still needs
a signed AiFinPay quote, so only our SDK could make it. That is
[ADR 0001](0001-x402-split-receiver.md).

## Until then

- The Node SDK settles one EVM purchase at a time per agent and chain. Processes on
  one host also take turns through a lock file per wallet and chain.
- If another host used the nonce first and nothing was signed yet, the SDK asks for
  a fresh quote, up to three attempts. After signing it never re-quotes, because
  that could pay twice; the revert costs gas and is reported.
- Give each host its own wallet. Two hosts on one wallet can also collide on the
  account's own transaction nonce, which V15 would not change.
- The splitter must never be given out as a plain payment address.
- The treasury must be an address that accepts the native coin.

## Consequences

- A new EIP-712 type and domain version: backend signer, SDKs, verifiers and the
  deployment registry change together, per chain.
- V14 and V15 run side by side until every issued V14 quote has expired.
- Third-party submission removes the check that makes a stolen signer key harmless
  to payers (`msg.sender == payer`). The authorization must therefore commit to the
  exact quote, not only to an amount.
- A new audit before any deployment.
