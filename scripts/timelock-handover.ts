/**
 * Moves v1.4 admin roles from the Safe to its timelock. Signs and sends nothing.
 *
 *   bun run timelock:handover prepare --network polygon --pauser 0x…
 *     writes the three Safe Transaction Builder batches
 *   bun run timelock:handover check --network polygon --pauser 0x… --rpc https://…
 *     reads the roles on chain and names the current step
 *
 * Needs deployments/<network>-timelock-latest.json from `deploy:timelock`.
 * Guide: docs/TIMELOCK_SETUP.md.
 */
import * as fs from "node:fs";
import * as path from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";
import { Contract, JsonRpcProvider, getAddress, id } from "ethers";
import type { DeploymentRecord } from "./lib/types.js";
import {
  ADMIN_ROLE,
  PAUSER_ROLE,
  handoverBatches,
  handoverPhase,
  type HandoverInput,
} from "./lib/timelock-handover.js";

const ROOT = path.join(path.dirname(fileURLToPath(import.meta.url)), "..");
const RPC_TIMEOUT_MS = 30_000;

interface TimelockRecord {
  chainId: number;
  timelock: {
    wrapper: string;
    controller: string;
    proposer: string;
    executor: string;
    minDelay: number;
  };
}

function readRecord<T>(file: string): T {
  const fullPath = path.join(ROOT, "deployments", file);
  if (!fs.existsSync(fullPath)) throw new Error(`Missing deployments/${file}.`);
  return JSON.parse(fs.readFileSync(fullPath, "utf8")) as T;
}

function loadInput(networkName: string, newPauser: string): HandoverInput {
  const { chainId, splitter } = readRecord<DeploymentRecord>(
    `${networkName}-v14-${networkName}-latest.json`,
  );
  if (!splitter) throw new Error(`The ${networkName} record has no v1.4 splitter.`);
  const record = readRecord<TimelockRecord>(`${networkName}-timelock-latest.json`);
  if (record.chainId !== chainId) throw new Error("The two records are for different chains.");
  const { controller, wrapper, proposer, executor, minDelay } = record.timelock;
  const safe = getAddress(splitter.admin);
  if (getAddress(proposer) !== safe || getAddress(executor) !== safe) {
    throw new Error(`The timelock's proposer and executor must both be the admin Safe ${safe}.`);
  }
  return {
    chainId,
    safe,
    splitter: splitter.address,
    tokenList: splitter.tokenList,
    profiles: splitter.profiles,
    timelock: controller,
    wrapper,
    newPauser,
    delaySeconds: minDelay,
  };
}

function prepare(networkName: string, input: HandoverInput): void {
  const directory = path.join(ROOT, "docs/safe-transactions");
  Object.entries(handoverBatches(input)).forEach(([step, batch], index) => {
    const file = path.join(directory, `${networkName}-timelock-${index + 1}-${step}.json`);
    fs.writeFileSync(file, `${JSON.stringify(batch, null, 2)}\n`);
    console.log(`Wrote ${path.relative(ROOT, file)}`);
  });
}

async function check(input: HandoverInput, rpcUrl: string): Promise<boolean> {
  const provider = new JsonRpcProvider(rpcUrl);
  const chainId = Number((await provider.getNetwork()).chainId);
  if (chainId !== input.chainId) {
    throw new Error(`The RPC serves chain ${chainId}, expected ${input.chainId}.`);
  }
  const abi = [
    "function hasRole(bytes32,address) view returns (bool)",
    "function getMinDelay() view returns (uint256)",
  ];
  const { safe, splitter, tokenList, profiles, timelock, wrapper, newPauser } = input;
  const hasRole = (target: string, role: string, account: string): Promise<boolean> =>
    new Contract(target, abi, provider).hasRole(role, account);

  const admins = await Promise.all(
    Object.entries({ splitter, tokenList, profiles }).map(async ([target, address]) => ({
      target,
      safe: await hasRole(address, ADMIN_ROLE, safe),
      timelock: await hasRole(address, ADMIN_ROLE, timelock),
      wrapper: await hasRole(address, ADMIN_ROLE, wrapper),
    })),
  );
  const state = {
    admins,
    safeIsPauser: await hasRole(splitter, PAUSER_ROLE, safe),
    newPauserIsPauser: await hasRole(splitter, PAUSER_ROLE, newPauser),
    wrapperIsTimelockAdmin: await hasRole(timelock, ADMIN_ROLE, wrapper),
    safeCanPropose: await hasRole(timelock, id("PROPOSER_ROLE"), safe),
    safeCanExecute: await hasRole(timelock, id("EXECUTOR_ROLE"), safe),
    delaySeconds: Number(await new Contract(timelock, abi, provider).getMinDelay()),
  };
  const { phase, problems } = handoverPhase(state);
  console.table(admins);
  console.log(`Step: ${phase}`);
  problems.forEach((problem) => console.error(`❌ ${problem}`));
  provider.destroy();
  return problems.length === 0;
}

async function main(): Promise<void> {
  const { positionals, values } = parseArgs({
    allowPositionals: true,
    options: {
      network: { type: "string" },
      pauser: { type: "string" },
      rpc: { type: "string" },
    },
  });
  const [command] = positionals;
  if (!values.network || !values.pauser || !["prepare", "check"].includes(command)) {
    throw new Error(
      "Usage: timelock-handover.ts prepare|check --network <name> --pauser <address>",
    );
  }
  const input = loadInput(values.network, values.pauser);
  if (command === "prepare") return prepare(values.network, input);
  if (!values.rpc) throw new Error("check needs --rpc <url>.");
  const timer = setTimeout(() => {
    console.error("The RPC did not answer in time.");
    process.exit(1);
  }, RPC_TIMEOUT_MS);
  const isConsistent = await check(input, values.rpc);
  clearTimeout(timer);
  if (!isConsistent) process.exitCode = 1;
}

main().catch((error: unknown) => {
  console.error(error instanceof Error ? error.message : error);
  process.exitCode = 1;
});
