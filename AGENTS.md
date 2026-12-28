# Agent Instructions — AiFinPay EVM Contracts

Primary instructions: `node_modules/@daochild/agents-config/AGENTS.md` — read in full and follow unless overridden below.

## Scope of work

- **Do only the job asked.** Implement exactly what was requested — nothing more, nothing less.
- **Do not over-engineer.** No speculative abstractions, no "just in case" parameters, no future-proofing for hypothetical requirements that were not asked for.
- **Do not add networks, chains, config keys, or hooks unless explicitly requested.** If a task is scoped to one network, file, or contract, keep changes within that scope.
- **Do not refactor unrelated code.** Touch only what the task requires. If you spot something unrelated, mention it — do not silently change it.
- **YAGNI is the rule.** Build what is needed now; defer what is not. Ask before introducing a new abstraction, dependency, or config surface.

## Package manager

- Use **Bun** only. `package-lock.json` was removed; the lockfile is `bun.lock`.
- Setup: `bun install`
- Required Node version: `22.13.0+` (Hardhat 3 requirement).

## Protocol scope

- The active protocol is the splitter-only v1.4 design with EIP-712 signed quotes, multi-route settlement, and RBAC.
- Active contracts: `B2BSplitterV14`, `TokenList`, `Profiles`, and `TimelockWrapper`.
- `X402FeeRouter` and `X402FeeVault` settle standard x402 payments; `GasReserve` and `GasTank` keep the network cost and the relayer's gas (`docs/adr/0004-x402-fee-router.md`). Test networks only until an external audit.
- Payment flows, gas and who pays: `docs/X402_NATIVE_PAYMENT_FLOW.md` and `docs/X402_EXTERNAL_PAYMENT_FLOW.md`.

## Day-to-day commands

```bash
bun run build              # hardhat compile v1.4 contracts
bun test                   # hardhat test mocha (v1.4 suite)
bun run lint               # solhint 'contracts/**/*.sol'
bun run prettify:check     # prettier --check matched .sol/.ts files
bun run prettify           # prettier --write matched .sol/.ts files
forge test                 # foundry tests (default 256 fuzz runs each)
```

## v1.4-only commands

```bash
bun test --grep "v1.4"      # v14 unit tests (file is test/B2BSplitter.v14.test.ts)
bun run deploy              # polygon mainnet v1.4
bun run deploy --network amoy # amoy testnet v1.4
bun run deploy:local        # local EDR network v1.4 (deploys mocks)
```

## CI order

```text
bun install → bun run build → bun test → bun run lint → bun run prettify:check
```

No separate typecheck step; Hardhat/TypeScript compilation is exercised during `build` and `test`. Foundry runs in a separate CI job (`foundry`): `forge test`, with `forge-std` cloned into the untracked `lib/` path that `foundry.toml` remaps.

## Toolchain quirks

- **Hardhat v3.x**, **Ethers.js v6**, **Mocha**, **Chai 5**, **TypeScript 5.9**, ESM `"type": "module"`, `NodeNext` resolution.
- **Solidity `0.8.35`**, EVM target `cancun`, optimizer `viaIR: true`, `runs: 10000`.
- **Tests and scripts must create a network connection** before using `ethers`:
  ```ts
  import { network } from "hardhat";
  const { ethers, networkHelpers } = await network.create();
  ```
  See `test/fixtures.ts` for the canonical pattern. Tests import `{ ethers, loadFixture }` from `./fixtures` (relative path; `../fixtures` is wrong and will fail at runtime).
- Revert assertions use the Hardhat 3 matcher:
  - `.to.revert(ethers)` / `.not.to.revert(ethers)` (any revert)
  - `.to.be.revertedWith(...)` (revert reason string)
  - `.to.be.revertedWithCustomError(contract, "ErrorName")` (custom error)
- **Type generation**: `bun run build` writes `typechain-types/`. Tests import generated types from `typechain-types`.
- **Network configs live in `hardhat.config.ts`** and `config/v14-production-config.ts`. Production deploys primarily use `polygon` and `amoy`; registry pins addresses for 10+ chains.
- **`dotenv` is loaded by `hardhat.config.ts`** — place `.env` at repo root.

## Testing

- **Hardhat/Mocha**: `bun test` (v1.4 suite).
- **Foundry**: `forge test` (math + timelock invariants in `foundry-tests/`).
- **Single test**: `bun test --grep "test name"` or `forge test --match-test testName`.
- **Gas reports**: `forge test --gas-report`.
- Fixtures are in `test/fixtures.ts`: `fixtureV14()` deploys `B2BSplitterV14`, `MockERC20`, `TokenList`, and `Profiles`.
- See `docs/TESTING_GUIDE.md` for full testing documentation.

## Code style (enforced)

- **Prettier is mandatory** for all code matched by `scripts/lib/prettier.ts`: `contracts/**/*.sol`, `foundry-tests/**/*.sol`, `scripts/**/*.ts`, `test/**/*.ts`, `config/**/*.ts`, and `hardhat.config.ts`. Run `bun run prettify` after editing and verify with `bun run prettify:check`.
- **Solidity**: 4-space indentation, 120-char line limit, trailing commas none. Prettier overrides for `.sol` are in `.prettierrc`.
- **TypeScript**: follow `.prettierrc` defaults (2-space indentation, 100-char line limit, double quotes, semicolons, LF endings).
- Function args prefixed with `_`; NatSpec `@param` names must match.
- No raw `IERC20.transfer` / `transferFrom`; always use `SafeERC20`.
- `STABLE_DECIMALS_DIVISOR = 10_000` is the canonical USDC/USDT → internal-credit conversion.
- `setCore()` is one-way on legacy Core/Passport/mSECCO contracts (now removed from the repo).

## Environment variables for deploy/verify

- Testnets: `DEV_DEPLOYER_KEY`
- Mainnets: `PROD_DEPLOYER_KEY`
- Verification: `ETHERSCAN_API_KEY` (unified Etherscan v2) or legacy `POLYGONSCAN_API_KEY`.
- RPC overrides: `POLYGON_MAINNET_RPC`, `AMOY_RPC`, etc. — all have fallbacks.
- `.env` and `.env.local` must **never** be committed (`.aiignore` + `.opencode/opencode.json` deny rules already in place).

### Local development overrides

Create `.env.local` at repo root. It is loaded **after** `.env`, so values in `.env.local` override `.env` while `.env` remains the shared default. This is useful for per-developer keys, local RPC forks, or a different `FEE_PROFILE` during local deployment.

## Deployment flow

Deploy scripts default to the `production` build profile (`--build-profile production`).

### B2BSplitter v1.4 (current)

```bash
bun run deploy              # polygon mainnet
bun run deploy --network amoy # amoy testnet
```

Records the v1.4 splitter in `deployments/<network>-v14-<network>-latest.json`; see `docs/V14_DEPLOYMENT_CHECKLIST.md` for the full production bootstrap.

### Verify

```bash
bun run verify --network polygon
bun run verify --network amoy
```

Reads the latest deployment record for the selected network and source-verifies the recorded contracts.

### Timelock (production governance)

```bash
export SAFE_ADDRESS=0xYourGnosisSafeAddress
export EXECUTOR_ADDRESS=0xExecutorAddress   # can be same as SAFE
bun run deploy:timelock --network polygon
```

See `docs/TIMELOCK_SETUP.md` for the complete workflow. For v1.4 the TimelockController becomes the `ADMIN_ROLE` holder of `B2BSplitterV14`; the production bootstrap is documented in `docs/V14_DEPLOYMENT_CHECKLIST.md`.

## Registry / SDK addresses

- Canonical route registry: `registry/registry.json`. Never hand-edit `registry/generated/splitter-table.json` — it is generated from `registry/registry.json` by `scripts/generate-sdk-table.mjs` and CI fails on drift.
- `settlementEnabled` governs whether the SDK may route live traffic through a pinned v1.4 deployment; it is `false` until a paid end-to-end settlement is verified on that exact route.
- Testnet Amoy routes are `settlementEnabled: true` and owned by the deployer key, not the Safe.

## Canonical sources of truth

- `hardhat.config.ts`: authoritative network/verification/compiler config.
- `foundry.toml`: separate Foundry build profile (`contracts/`, `foundry-tests/`, `foundry-artifacts/`).
- `registry/registry.json`: canonical SDK payment targets and governance Safe.
- `README.md`: human-facing deployed addresses for Polygon mainnet.
- **Do not store configuration values in documentation files** — keep them only in canonical configuration files (e.g., `.env`, `.env.local`, `hardhat.config.ts`, `foundry.toml`, `registry/registry.json`, `config/v14-production-config.ts`, `deployments/<network>-v14-<network>-latest.json`). `README.md` may contain human-facing deployed addresses and orientation, not live config.

## Security & Governance

- **Timelock**: `TimelockWrapper` deploys a controller with a minimum 48-hour delay. `ADMIN_ROLE` operations are delayed only after the controller receives the target contracts' admin roles; `PAUSER_ROLE` can pause immediately.
- **Polygon governance record**: the v1.4 deployment lists the Gnosis Safe as the splitter's admin. Verify on-chain role assignments before describing governance as timelock-protected.
- **Fee caps**: hard-coded maximums (treasury 5%, IP creator 1%).
- **v1.4 RBAC**: `ADMIN_ROLE` (timelock) and `SIGN_OPERATOR_ROLE` (KMS-backed signer) are orthogonal — neither can do the other's job.
- See `docs/SECURITY_AUDIT.md`, `docs/ARCHITECTURE.md`, and `docs/V14_ARCHITECTURE.md` for full documentation.

## Dependency security

- `package.json` contains `overrides` that force patched transitive versions. Run `bun install` after editing overrides to regenerate `bun.lock`.
- A low-risk transitive advisory remains (`elliptic <=6.6.1`) because it is pinned by Ethers v6 / Hardhat v3 and cannot be resolved without a major toolchain migration.
