# External x402 payment flow

For agents that use a standard x402 v2 client and no AiFinPay SDK. Agents with our
SDK use the [native flow](X402_NATIVE_PAYMENT_FLOW.md).

Status on 2026-12-24: not live. The gateway route is off (`AIFP_X402_ENABLED`). The router is
not deployed to a public network and has no external audit; do not use it with real money.

| Part | Where |
|---|---|
| Contracts `X402FeeRouter`, `X402FeeVault`, `GasReserve`, `GasTank` | here, [ADR 0004](adr/0004-x402-fee-router.md) |
| Facilitator and hosted gateway | `aifinpay-web/backend`, its ADR 0059 |

The repository `AiFinPay-x402-Facilitator` is the earlier demo of both. Do not deploy it.

## Who pays what

**AiFinPay runs the facilitator. The agent pays for everything with one signature, in
the payment token.** It holds no native coin and sends no transaction.

| Cost | Paid first by | Borne by |
|---|---|---|
| Price of the resource | Agent | Agent |
| Network gas | AiFinPay's relayer, in the native coin, topped up from `GasTank` | Agent, through `gasAmount` |
| Protocol fee | Taken from the price | Merchant |
| Gas above `gasAmount`, and gas of reverted transactions | AiFinPay | AiFinPay |
| Deploying the router, once per network | AiFinPay | AiFinPay |

A standard client signs exactly the `amount` it is offered, so every cost must be
inside that number. An instruction cannot add a cost later.

## Calculation

```text
agent pays = price + gasAmount
fee        = floor(price × feeBps / 10000)
merchant   = price − fee
treasury   = fee
gasReserve = gasAmount
```

`feeBps` is set per merchant, 0 to 500. The merchant's share never pays for gas, and no
fee is charged on `gasAmount`. The router refuses a payment so small that a non-zero
rate rounds to no fee. Example: price 0.10 USDC, rate 1%, `gasAmount` 0.002 USDC.

| | USDC | Base units |
|---|---:|---:|
| **Agent pays** | **0.102** | **102000** |
| Merchant receives | 0.099 | 99000 |
| Treasury: fee | 0.001 | 1000 |
| Gas reserve: network cost | 0.002 | 2000 |

## Gas

Measured on 2026-12-24 on a local fork of Base, with Circle's deployed USDC; the first two rows and the
refill with `forge test --isolate`, after the gas reserve became a third recipient. The other two rows are
older, from before that. Prices that day: Base 0.006 gwei and ETH $1,523; Polygon
276 gwei and POL $0.057. Polygon costs use the gas measured on Base.

| Transaction | Gas | Base | Polygon |
|---|---:|---:|---:|
| `settle`, vault already exists | 139,900 | $0.0013 | $0.0022 |
| `settle`, first payment to a vault | 220,500 | $0.0020 | $0.0035 |
| `GasTank.refill`, first of the day | 85,700 | $0.0008 | $0.0013 |
| `settle` after someone else submitted the signature | 80,400 | $0.0007 | $0.0013 |
| Router deployment | 1,456,200 | $0.013 | $0.023 |

The backend prices `gasAmount` for each quote: the cost of a normal `settle` at the current gas price and a
rate at most 5 minutes old, plus 10%, rounded up to steps of 25%. The quote keeps it for 5 minutes. On
these prices that is about 0.0015 USDC on Base and 0.0029 USDC on Polygon.

A new `gasAmount` or rate gives a new `payTo`, and its first payment costs the higher gas again. That is why
the amount moves in steps: the same few addresses come back. Merchants with their own gate have a fixed value.

## Steps

```mermaid
sequenceDiagram
    participant A as Agent (standard x402 client)
    participant G as Hosted gateway
    participant F as Backend (facilitator)
    participant R as X402FeeRouter and vault
    A->>G: GET /resource
    G->>F: price and merchant
    F-->>G: amount = price + gasAmount, payTo = vault
    G-->>A: 402 + PAYMENT-REQUIRED
    A->>A: signs an EIP-3009 transfer to the vault
    A->>G: GET /resource + PAYMENT-SIGNATURE
    G->>F: redeem
    F->>R: settle(...), gas paid by the relayer
    R-->>R: merchant, treasury and gas reserve paid in the same transaction
    F-->>G: paid
    G-->>A: 200 + resource + PAYMENT-RESPONSE
```

`payTo` is a CREATE2 address computed from the merchant, treasury, gas reserve, rate, `gasAmount` and
policy id. By signing it the agent signs the terms; the facilitator cannot change them or
redirect the money.

If someone submits the signature straight to the token first, the money waits in the vault.
Our `settle` then pays it out instead of reverting, and anyone can do the same with `sweep`,
on the same terms. If the token refuses one recipient, `settle` reverts and the agent is not
charged. Money already in the vault is different: `sweep` pays the others and keeps the
refused share for a later sweep.

## What the agent receives

The decoded `PAYMENT-REQUIRED` header, shortened:

```json
{
  "x402Version": 2,
  "resource": { "url": "https://<gateway>/<resource>" },
  "accepts": [
    {
      "scheme": "exact",
      "network": "eip155:8453",
      "amount": "102000",
      "asset": "0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913",
      "payTo": "<vault address>",
      "maxTimeoutSeconds": 300,
      "extra": {
        "name": "USD Coin",
        "version": "2",
        "assetTransferMethod": "eip3009",
        "providerAmount": "99000",
        "feeAmount": "1000",
        "gasAmount": "2000",
        "feeBps": 100,
        "quote": "<opaque, return it unchanged>"
      }
    }
  ]
}
```

| Answer | Meaning | The agent should |
|---|---|---|
| 402 | Not paid | Sign one payment |
| 200 | Paid and delivered | Keep `PAYMENT-RESPONSE` |
| 503 | Unfinished or unknown | Retry with the **same** signature |
| 409 | This payment was already used | Sign a new one only for a new request |
| 502 with `charged: true` | Paid, but the merchant's site failed | Retry with the same signature |

## Instruction for the agent

Text to give to an external agent:

```text
This API is paid through x402 v2 (scheme "exact", EIP-3009 stablecoin).

1. Request the resource. On HTTP 402, decode the PAYMENT-REQUIRED header.
2. "amount" is the full price in token base units. It already includes the
   protocol fee and the network gas (shown in extra.gasAmount). Add nothing.
3. You need only the payment token. You do not need ETH or POL, and you must
   not send a transaction yourself.
4. Pay only if the amount is within your user's spending limit and you trust
   the network and the token. Otherwise stop and ask the user.
5. Sign the exact amount to the exact payTo with your x402 client. Repeat the
   same request (method, URL and body) with the PAYMENT-SIGNATURE header.
6. On 503, a timeout, or 502 with "charged": true, do not sign again. Repeat
   the request with the same PAYMENT-SIGNATURE.
7. On 409 this payment was already used. Sign a new one only for a new request.
8. On 200, keep the PAYMENT-RESPONSE header as proof of payment.
```

The client may have its own limit: `@x402/fetch` 2.35.0 refuses more than $1 per payment
by default, counting price and gas together. Only its owner should raise it.
