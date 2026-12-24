# Architecture decision records

Contracts here are not upgradeable. A change to one is a new contract at a new
address, so it is decided in an ADR first; an ADR deploys nothing.

| ADR | Title | Status |
|---|---|---|
| [0001](0001-x402-split-receiver.md) | A per-merchant receiver contract takes x402 payments | superseded by 0004 |
| [0002](0002-splitter-v15.md) | Splitter V15 replaces V14 rather than patching it | proposed |
| [0003](0003-admin-roles-behind-a-timelock.md) | Admin roles move behind a timelock; the pauser is a separate Safe | proposed |
| [0004](0004-x402-fee-router.md) | A fee router settles and splits standard x402 payments | accepted for test networks |
