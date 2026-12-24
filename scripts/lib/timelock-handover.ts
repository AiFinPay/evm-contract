// Safe batches that move v1.4 admin roles from the Safe to a TimelockController.
//
// The last step is itself a timelock operation: the controller revokes the
// Safe's roles. If the controller cannot act, that call reverts as a whole and
// the Safe keeps every role, so no order of signing can leave a target without
// an admin.
import { AbiCoder, Interface, ZeroHash, getAddress, id } from "ethers";

export const ADMIN_ROLE = ZeroHash;
export const PAUSER_ROLE = id("PAUSER_ROLE");
export const MIN_DELAY_SECONDS = 48 * 60 * 60;

export interface HandoverInput {
  chainId: number;
  safe: string;
  splitter: string;
  tokenList: string;
  profiles: string;
  timelock: string;
  wrapper: string;
  newPauser: string;
  delaySeconds: number;
}

interface AbiInput {
  name: string;
  type: string;
  internalType: string;
}

/** One call in the format the Safe Transaction Builder imports. */
export interface SafeTransaction {
  to: string;
  value: string;
  data: null;
  contractMethod: { inputs: AbiInput[]; name: string; payable: boolean };
  contractInputsValues: Record<string, string>;
}

export interface SafeBatch {
  version: "1.0";
  chainId: string;
  createdAt: number;
  meta: {
    name: string;
    description: string;
    txBuilderVersion: string;
    createdFromSafeAddress: string;
    createdFromOwnerAddress: string;
  };
  transactions: SafeTransaction[];
}

const ROLES = new Interface(["function revokeRole(bytes32 role, address account)"]);

function call(to: string, name: string, args: [string, string, string][]): SafeTransaction {
  return {
    to,
    value: "0",
    data: null,
    contractMethod: {
      inputs: args.map(([argName, type]) => ({ name: argName, type, internalType: type })),
      name,
      payable: false,
    },
    contractInputsValues: Object.fromEntries(args.map(([argName, , value]) => [argName, value])),
  };
}

/** The calldata the Transaction Builder produces for a call. */
export function encodeTransaction({
  contractMethod,
  contractInputsValues,
}: SafeTransaction): string {
  const types = contractMethod.inputs.map((input) => input.type);
  const values = contractMethod.inputs.map(({ name, type }) => {
    const value = contractInputsValues[name];
    return type.endsWith("[]") ? value.slice(1, -1).split(",") : value;
  });
  const selector = id(`${contractMethod.name}(${types.join(",")})`).slice(0, 10);
  return selector + AbiCoder.defaultAbiCoder().encode(types, values).slice(2);
}

/** Addresses in checksum form; refuses a pauser that defeats the separation. */
function checked(input: HandoverInput): HandoverInput {
  const addresses = Object.fromEntries(
    (
      ["safe", "splitter", "tokenList", "profiles", "timelock", "wrapper", "newPauser"] as const
    ).map((key) => [key, getAddress(input[key])]),
  );
  const result = { ...input, ...addresses };
  if (result.newPauser === result.safe) {
    throw new Error("The new pauser must not be the admin Safe.");
  }
  if (result.newPauser === result.timelock || result.newPauser === result.wrapper) {
    throw new Error("A pauser behind the timelock could not pause at once.");
  }
  if (result.delaySeconds < MIN_DELAY_SECONDS) {
    throw new Error(`Timelock delay ${result.delaySeconds}s is shorter than 48 hours.`);
  }
  return result;
}

/** The operation the timelock runs: remove the Safe's roles from all targets at once. */
export function revokeOperation(input: HandoverInput) {
  const { chainId, safe, splitter, tokenList, profiles } = checked(input);
  const revokeAdmin = ROLES.encodeFunctionData("revokeRole", [ADMIN_ROLE, safe]);
  return {
    targets: [splitter, tokenList, profiles, splitter],
    values: ["0", "0", "0", "0"],
    payloads: [
      revokeAdmin,
      revokeAdmin,
      revokeAdmin,
      ROLES.encodeFunctionData("revokeRole", [PAUSER_ROLE, safe]),
    ],
    predecessor: ZeroHash,
    salt: id(`aifinpay:v1.4:timelock-handover:${chainId}`),
  };
}

export function handoverBatches(
  input: HandoverInput,
  createdAt = Date.now(),
): { grant: SafeBatch; schedule: SafeBatch; execute: SafeBatch } {
  const { chainId, safe, splitter, tokenList, profiles, timelock, wrapper, newPauser } =
    checked(input);
  const operation = revokeOperation(input);
  const list = (values: string[]) => `[${values.join(",")}]`;
  const operationArgs: [string, string, string][] = [
    ["targets", "address[]", list(operation.targets)],
    ["values", "uint256[]", list(operation.values)],
    ["payloads", "bytes[]", list(operation.payloads)],
    ["predecessor", "bytes32", operation.predecessor],
    ["salt", "bytes32", operation.salt],
  ];
  const batch = (
    name: string,
    description: string,
    transactions: SafeTransaction[],
  ): SafeBatch => ({
    version: "1.0",
    chainId: String(chainId),
    createdAt,
    meta: {
      name,
      description,
      txBuilderVersion: "1.18.0",
      createdFromSafeAddress: safe,
      createdFromOwnerAddress: "",
    },
    transactions,
  });

  return {
    grant: batch(
      "Timelock handover 1 of 3: grant",
      `Grant DEFAULT_ADMIN_ROLE on the splitter, TokenList and Profiles to timelock ${timelock}, PAUSER_ROLE to ${newPauser}, and drop the wrapper's admin role on the timelock. The Safe keeps its roles.`,
      [
        ...[splitter, tokenList, profiles].map((target) =>
          call(target, "grantRole", [
            ["role", "bytes32", ADMIN_ROLE],
            ["account", "address", timelock],
          ]),
        ),
        call(splitter, "grantRole", [
          ["role", "bytes32", PAUSER_ROLE],
          ["account", "address", newPauser],
        ]),
        call(wrapper, "destroy", []),
      ],
    ),
    schedule: batch(
      "Timelock handover 2 of 3: schedule",
      `Schedule on timelock ${timelock} the removal of this Safe's admin and pauser roles. Nothing changes until it is executed, and it can be cancelled.`,
      [
        call(timelock, "scheduleBatch", [
          ...operationArgs,
          ["delay", "uint256", String(input.delaySeconds)],
        ]),
      ],
    ),
    execute: batch(
      "Timelock handover 3 of 3: execute",
      `After the delay: timelock ${timelock} removes this Safe's admin and pauser roles. From then on every admin change waits for the delay.`,
      [call(timelock, "executeBatch", operationArgs)],
    ),
  };
}

export interface HandoverState {
  /** Per target: who holds DEFAULT_ADMIN_ROLE. */
  admins: { target: string; safe: boolean; timelock: boolean; wrapper: boolean }[];
  safeIsPauser: boolean;
  newPauserIsPauser: boolean;
  wrapperIsTimelockAdmin: boolean;
  safeCanPropose: boolean;
  safeCanExecute: boolean;
  delaySeconds: number;
}

export type HandoverPhase = "not-started" | "granted" | "complete";

/** Which step the chain is at, and everything that contradicts it. */
export function handoverPhase(state: HandoverState): { phase: HandoverPhase; problems: string[] } {
  const all = (key: "safe" | "timelock") => state.admins.every((admin) => admin[key]);
  const none = (key: "safe" | "timelock") => state.admins.every((admin) => !admin[key]);

  let phase: HandoverPhase = "granted";
  if (none("timelock")) phase = "not-started";
  else if (all("timelock") && none("safe")) phase = "complete";

  const problems: string[] = [];
  const expect = (isTrue: boolean, message: string) => {
    if (!isTrue) problems.push(message);
  };
  for (const { target, safe, timelock, wrapper } of state.admins) {
    expect(safe || timelock, `${target}: neither the Safe nor the timelock is admin`);
    expect(!wrapper, `${target}: the wrapper is admin`);
  }
  expect(state.safeCanPropose, "the Safe is not a proposer of the timelock");
  expect(state.safeCanExecute, "the Safe is not an executor of the timelock");
  expect(state.delaySeconds >= MIN_DELAY_SECONDS, "the timelock delay is shorter than 48 hours");
  if (phase === "not-started") return { phase, problems };

  expect(all("timelock"), "the timelock is not admin of every target");
  expect(state.newPauserIsPauser, "the new pauser has no PAUSER_ROLE");
  expect(!state.wrapperIsTimelockAdmin, "the wrapper is still admin of the timelock");
  if (phase === "complete") expect(!state.safeIsPauser, "the admin Safe is still a pauser");
  else expect(all("safe"), "the Safe lost its role on some targets only");
  return { phase, problems };
}
