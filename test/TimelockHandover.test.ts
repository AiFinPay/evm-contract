import { expect } from "chai";
import { ethers, fixtureV14, loadFixture, networkHelpers } from "./fixtures";
import {
  ADMIN_ROLE,
  MIN_DELAY_SECONDS,
  PAUSER_ROLE,
  encodeTransaction,
  handoverBatches,
  handoverPhase,
  type SafeBatch,
} from "../scripts/lib/timelock-handover";

/** v1.4 as deployed: one Safe is admin and pauser. A plain account stands in for it. */
async function fixtureHandover() {
  const { owner: safe, attacker: newPauser, splitter, tokenList, profiles } = await fixtureV14();
  const safeAddress = await safe.getAddress();
  if (!(await splitter.hasRole(PAUSER_ROLE, safeAddress))) {
    await splitter.connect(safe).grantPauserRole(safeAddress);
  }
  const wrapper = await (
    await ethers.getContractFactory("TimelockWrapper")
  ).deploy(safeAddress, safeAddress, MIN_DELAY_SECONDS);
  const timelock = new ethers.Contract(
    await wrapper.TIMELOCK(),
    ["function hasRole(bytes32,address) view returns (bool)"],
    ethers.provider,
  );
  const input = {
    chainId: 31337,
    safe: safeAddress,
    splitter: await splitter.getAddress(),
    tokenList: await tokenList.getAddress(),
    profiles: await profiles.getAddress(),
    timelock: await timelock.getAddress(),
    wrapper: await wrapper.getAddress(),
    newPauser: await newPauser.getAddress(),
    delaySeconds: MIN_DELAY_SECONDS,
  };
  const send = async (batch: SafeBatch) => {
    for (const transaction of batch.transactions) {
      await safe.sendTransaction({ to: transaction.to, data: encodeTransaction(transaction) });
    }
  };
  return {
    safe,
    newPauser,
    targets: [splitter, tokenList, profiles],
    timelock,
    input,
    send,
  };
}

describe("Timelock handover batches", () => {
  it("moves every admin role to the timelock and pausing to the new pauser", async () => {
    const { safe, newPauser, targets, timelock, input, send } = await loadFixture(fixtureHandover);
    const [splitter] = targets;
    const { grant, schedule, execute } = handoverBatches(input);

    await send(grant);
    expect(await timelock.hasRole(ADMIN_ROLE, input.wrapper)).to.equal(false);
    await send(schedule);
    await expect(send(execute)).to.be.revert(ethers);
    for (const target of targets) {
      expect(await target.hasRole(ADMIN_ROLE, input.safe)).to.equal(true);
    }

    await networkHelpers.time.increase(MIN_DELAY_SECONDS);
    await send(execute);
    for (const target of targets) {
      expect(await target.hasRole(ADMIN_ROLE, input.timelock)).to.equal(true);
      expect(await target.hasRole(ADMIN_ROLE, input.safe)).to.equal(false);
      expect(await target.hasRole(ADMIN_ROLE, input.wrapper)).to.equal(false);
    }
    await expect(splitter.connect(safe).setTreasury(input.safe)).to.be.revert(ethers);
    await expect(splitter.connect(safe).pause()).to.be.revert(ethers);
    await splitter.connect(newPauser).pause();
    await expect(splitter.connect(newPauser).unpause()).to.be.revert(ethers);
  });

  it("leaves the Safe in charge when the timelock was never granted the roles", async () => {
    const { targets, input, send } = await loadFixture(fixtureHandover);
    const { schedule, execute } = handoverBatches(input);

    await send(schedule);
    await networkHelpers.time.increase(MIN_DELAY_SECONDS);

    await expect(send(execute)).to.be.revert(ethers);
    for (const target of targets) {
      expect(await target.hasRole(ADMIN_ROLE, input.safe)).to.equal(true);
    }
  });

  it("refuses a pauser that is the Safe or sits behind the timelock", async () => {
    const { input } = await loadFixture(fixtureHandover);

    expect(() => handoverBatches({ ...input, newPauser: input.safe })).to.throw("admin Safe");
    expect(() => handoverBatches({ ...input, newPauser: input.timelock })).to.throw("at once");
    expect(() => handoverBatches({ ...input, delaySeconds: 60 })).to.throw("48 hours");
  });

  it("names the step and reports roles that contradict it", () => {
    const admins = (safe: boolean, timelock: boolean) =>
      ["splitter", "tokenList", "profiles"].map((target) => ({
        target,
        safe,
        timelock,
        wrapper: false,
      }));
    const granted = {
      admins: admins(true, true),
      safeIsPauser: true,
      newPauserIsPauser: true,
      wrapperIsTimelockAdmin: false,
      safeCanPropose: true,
      safeCanExecute: true,
      delaySeconds: MIN_DELAY_SECONDS,
    };

    expect(handoverPhase({ ...granted, admins: admins(true, false) }).phase).to.equal(
      "not-started",
    );
    expect(handoverPhase(granted)).to.deep.equal({ phase: "granted", problems: [] });
    expect(
      handoverPhase({ ...granted, admins: admins(false, true), safeIsPauser: false }),
    ).to.deep.equal({ phase: "complete", problems: [] });
    expect(handoverPhase({ ...granted, admins: admins(false, true) }).problems).to.deep.equal([
      "the admin Safe is still a pauser",
    ]);
    const [first, ...rest] = granted.admins;
    expect(
      handoverPhase({ ...granted, admins: [{ ...first, timelock: false }, ...rest] }).problems,
    ).to.deep.equal(["the timelock is not admin of every target"]);
  });
});
