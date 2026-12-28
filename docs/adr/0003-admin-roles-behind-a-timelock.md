# ADR 0003 — Admin roles move behind a timelock; the pauser is a separate Safe

Date: 2026-12-23. Status: proposed; needs contract owner and Safe signers.

## Context

On the deployed v1.4 contracts one Gnosis Safe holds both `DEFAULT_ADMIN_ROLE`
and the power to pause. A threshold of its signers can, in one transaction and
without notice, change a route's fee up to the contract's limits, replace the
treasury, allow a token, or appoint a quote signer. `TimelockWrapper` exists and
is tested but governs nothing, while documents and a contract comment described
the delay as if it were in force. The documents are corrected with this ADR; the
comment in `B2BSplitterV14.sol` stays, because the source must match the verified
bytecode.

## Decision

1. Deploy the `TimelockController` through `TimelockWrapper` with its 48-hour
   minimum delay.
2. Grant it `DEFAULT_ADMIN_ROLE` on `B2BSplitterV14`, `Profiles` and `TokenList`,
   then let the timelock itself revoke the role from the Safe.
3. Give `PAUSER_ROLE` to a second Safe with different signers or a lower
   threshold. Pausing stays instant; unpausing goes through the timelock.

No contract code changes: this is role assignment on existing deployments.
`scripts/timelock-handover.ts` writes the Safe batches and reads the roles back;
`test/TimelockHandover.test.ts` runs the whole sequence.
Procedure: [TIMELOCK_SETUP.md](../TIMELOCK_SETUP.md).

## Why

- A delay lets merchants and payers see a fee or treasury change before it applies,
  and lets signers cancel one made with stolen keys.
- A pauser that is also the admin gives an attacker both powers, or forces the
  emergency key to be as slow to use as the governance key.

## Consequences

- A leaked quote signer can no longer be revoked at once. The answer becomes
  "pause now, revoke after 48 hours", so settlements stop for that time. This is
  the main cost and must be accepted knowingly.
- Revoking the Safe's role directly, before the timelock is proven to work, could
  leave the contracts without an admin. As a timelock operation the revocation
  either works and proves the timelock, or reverts and changes nothing.
- Each chain is migrated and recorded in `deployments/` separately. Until a chain
  is done, documents must say that its Safe acts without delay.
