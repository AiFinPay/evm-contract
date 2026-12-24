# Timelock Setup Guide

<!-- governance-status: direct-safe -->

This guide covers deploying a `TimelockController` and transferring v1.4 admin roles to it. A Polygon v1.4 deployment record lists the Gnosis Safe as the splitter admin; the repository contains no Polygon timelock deployment record. Confirm current on-chain state before scheduling governance changes.

## Deploy the timelock

Set the deployer, Safe proposer, and executor:

```bash
export PROD_DEPLOYER_KEY=0x...
export SAFE_ADDRESS=0xYourGnosisSafeAddress
export EXECUTOR_ADDRESS=$SAFE_ADDRESS
bun run deploy:timelock --network polygon
```

The script deploys `TimelockWrapper` and its `TimelockController`, configured with a 48-hour minimum delay, then records both addresses in `deployments/polygon-timelock-latest.json`. It does not transfer any target roles. The controller does not govern a contract until that contract's admin role is transferred.

```bash
export TIMELOCK=$(jq -r '.timelock.controller' deployments/polygon-timelock-latest.json)
export WRAPPER=$(jq -r '.timelock.wrapper' deployments/polygon-timelock-latest.json)
```

## Transfer v1.4 admin roles

The targets are `B2BSplitterV14`, `TokenList`, and `Profiles`. Do one chain at a
time, a testnet first.

Choose the new pauser: a second Safe with other signers or a lower threshold. Then
write the three batches for the Safe Transaction Builder. Nothing is signed or sent:

```bash
bun run timelock:handover prepare --network polygon --pauser 0xYourPauserSafe
```

1. **Grant** (`…-timelock-1-grant.json`). The timelock becomes admin of each target
   and the new Safe a pauser; the wrapper gives up its admin role on the timelock.
   The admin Safe keeps its roles. Then run `check` (below); it must print
   `Step: granted` and no problems.
2. **Schedule** (`…-timelock-2-schedule.json`). The timelock is asked to remove the
   Safe's admin and pauser roles after 48 hours. Until then the Safe can cancel.
3. **Execute** (`…-timelock-3-execute.json`), after the delay. `check` must print
   `Step: complete`.

The timelock revokes the Safe, not the Safe itself. If the timelock cannot act, step
3 reverts as a whole and the Safe keeps every role, so no target is left without an
admin.

Before step 3, agree on the answer to a leaked quote signer: the pauser pauses at
once, and the signer is revoked 48 hours later.

## Verify

```bash
bun run timelock:handover check --network polygon --pauser 0xYourPauserSafe --rpc $POLYGON_MAINNET_RPC
```

It reads the roles of the Safe, timelock, wrapper and pauser, and exits with an error
if they contradict the current step. It cannot list unknown role holders; look for
other `RoleGranted` events in a block explorer.

By hand: for each target, verify that the TimelockController has `DEFAULT_ADMIN_ROLE` and that the Safe and wrapper do not. Also confirm the controller's minimum delay is at least `172800` seconds:

```bash
cast call $TIMELOCK "getMinDelay()" --rpc-url $POLYGON_MAINNET_RPC
cast call $SPLITTER_V14 "hasRole(bytes32,address)" \
  0x0000000000000000000000000000000000000000000000000000000000000000 \
  $TIMELOCK --rpc-url $POLYGON_MAINNET_RPC
cast call $SPLITTER_V14 "hasRole(bytes32,address)" \
  0x0000000000000000000000000000000000000000000000000000000000000000 \
  $SAFE_ADDRESS --rpc-url $POLYGON_MAINNET_RPC
```

Repeat the role checks for `TokenList` and `Profiles`. Confirm signer and pauser roles, route profiles, and token allow-list state against the deployment record. Update deployment metadata only after the corresponding on-chain and route-specific checks have succeeded. Deploying a controller alone is not evidence that admin actions are timelocked.

## References

- `contracts/TimelockWrapper.sol` — wrapper role-transfer behavior.
- `docs/V14_DEPLOYMENT_CHECKLIST.md` — deployment and post-deployment checks.
- `scripts/verify-governance-docs.mjs` — checks governance markers against configured on-chain owners.
