import { expect } from "chai";
import { ethers, loadFixture, networkHelpers } from "./fixtures";

const PAYER_KEY = "0x00000000000000000000000000000000000000000000000000000000000a11ce";
const GAS = 2_000n;
const ONE_USDC = 1_000_000n;

interface X402Fixture {
  owner: any;
  facilitator: any;
  provider: any;
  treasury: any;
  reserve: any;
  relayer: any;
  attacker: any;
  payer: any;
  router: any;
  token: any;
  gasReserve: any;
  gasTank: any;
}

async function fixtureX402(): Promise<X402Fixture> {
  const [owner, facilitator, provider, treasury, reserve, relayer, attacker] =
    await ethers.getSigners();
  const payer = new ethers.Wallet(PAYER_KEY);

  const router = await (await ethers.getContractFactory("X402FeeRouter")).deploy();
  const token = await (await ethers.getContractFactory("MockUSD3009")).deploy();
  const gasReserve = await (
    await ethers.getContractFactory("GasReserve")
  ).deploy(await owner.getAddress());
  const gasTank = await (
    await ethers.getContractFactory("GasTank")
  ).deploy(
    await owner.getAddress(),
    await relayer.getAddress(),
    ethers.parseEther("1"),
    ethers.parseEther("3"),
    ethers.parseEther("5"),
  );
  // A refill is only due while the relayer holds less than minBalance.
  await networkHelpers.setBalance(await relayer.getAddress(), 0n);

  return {
    owner,
    facilitator,
    provider,
    treasury,
    reserve,
    relayer,
    attacker,
    payer,
    router,
    token,
    gasReserve,
    gasTank,
  };
}

async function deadline(offset = 3600) {
  const block = await ethers.provider.getBlock("latest");
  return BigInt((block?.timestamp || Math.floor(Date.now() / 1000)) + offset);
}

let nonceCounter = 0n;
function nextNonce() {
  return ethers.zeroPadValue(ethers.toBeHex(nonceCounter++), 32);
}

async function makeTerms(fixture: X402Fixture, overrides: Record<string, any> = {}) {
  return {
    provider: overrides.provider ?? (await fixture.provider.getAddress()),
    treasury: overrides.treasury ?? (await fixture.treasury.getAddress()),
    gasReserve: overrides.gasReserve ?? (await fixture.reserve.getAddress()),
    feeBps: overrides.feeBps ?? 100,
    gasAmount: overrides.gasAmount ?? 0n,
    policyId: overrides.policyId ?? ethers.zeroPadValue(ethers.toBeHex(1), 32),
  };
}

async function makeAuth(payer: string, value: bigint, nonce = nextNonce()) {
  return {
    from: payer,
    value,
    validAfter: 0n,
    validBefore: await deadline(60),
    nonce,
  };
}

async function signAuth(fixture: X402Fixture, to: string, auth: any) {
  const { chainId } = await ethers.provider.getNetwork();
  const domain = {
    name: "USDC",
    version: "2",
    chainId,
    verifyingContract: await fixture.token.getAddress(),
  };
  const types = {
    TransferWithAuthorization: [
      { name: "from", type: "address" },
      { name: "to", type: "address" },
      { name: "value", type: "uint256" },
      { name: "validAfter", type: "uint256" },
      { name: "validBefore", type: "uint256" },
      { name: "nonce", type: "bytes32" },
    ],
  };
  return await fixture.payer.signTypedData(domain, types, {
    from: auth.from,
    to,
    value: auth.value,
    validAfter: auth.validAfter,
    validBefore: auth.validBefore,
    nonce: auth.nonce,
  });
}

async function vaultAt(fixture: X402Fixture, vaultAddr: string) {
  return await ethers.getContractAt("X402FeeVault", vaultAddr);
}

async function settle(
  fixture: X402Fixture,
  terms: any,
  auth: any,
  signature?: string,
  caller = fixture.facilitator,
) {
  const vault = await fixture.router.vaultOf(terms);
  const sig = signature ?? (await signAuth(fixture, vault, auth));
  return fixture.router.connect(caller).settle(terms, await fixture.token.getAddress(), auth, sig);
}

describe("X402FeeRouter — settlement", () => {
  it("splits gross: fee out of the price, network cost on top, events emitted", async () => {
    const fixture = await loadFixture(fixtureX402);

    const { router, token, provider, treasury, reserve } = fixture;
    const terms = await makeTerms(fixture, { feeBps: 100, gasAmount: GAS });
    const vault = await router.vaultOf(terms);
    const value = ONE_USDC + GAS;
    const auth = await makeAuth(fixture.payer.address, value);
    await token.mint(fixture.payer.address, value);

    await expect(settle(fixture, terms, auth))
      .to.emit(router, "Settled")
      .withArgs(
        vault,
        fixture.payer.address,
        auth.nonce,
        await token.getAddress(),
        990_000n,
        10_000n,
        GAS,
        terms.policyId,
      )
      .and.to.emit(router, "GasCollected")
      .withArgs(await reserve.getAddress(), await token.getAddress(), vault, GAS);

    expect(await token.balanceOf(await provider.getAddress())).to.equal(990_000n);
    expect(await token.balanceOf(await treasury.getAddress())).to.equal(10_000n);
    expect(await token.balanceOf(await reserve.getAddress())).to.equal(GAS);
    expect(await token.balanceOf(vault)).to.equal(0n);
    expect(await token.balanceOf(fixture.payer.address)).to.equal(0n);
  });

  it("pays everything to the provider at zero fee and zero gas", async () => {
    const fixture = await loadFixture(fixtureX402);

    const { token, provider } = fixture;
    const terms = await makeTerms(fixture, { feeBps: 0, gasAmount: 0n });
    const auth = await makeAuth(fixture.payer.address, ONE_USDC);
    await token.mint(fixture.payer.address, ONE_USDC);
    await settle(fixture, terms, auth);
    expect(await token.balanceOf(await provider.getAddress())).to.equal(ONE_USDC);
    expect(await token.balanceOf(await fixture.treasury.getAddress())).to.equal(0n);
    expect(await token.balanceOf(await fixture.reserve.getAddress())).to.equal(0n);
  });

  it("vault address commits to every term", async () => {
    const fixture = await loadFixture(fixtureX402);
    const { router } = fixture;
    const base = await router.vaultOf(await makeTerms(fixture, { gasAmount: GAS }));
    const changes: Record<string, any>[] = [
      { feeBps: 101 },
      { provider: ethers.Wallet.createRandom().address },
      { treasury: ethers.Wallet.createRandom().address },
      { gasReserve: ethers.Wallet.createRandom().address },
      { policyId: ethers.zeroPadValue(ethers.toBeHex(2), 32) },
      { gasAmount: 1n },
    ];
    for (const change of changes) {
      const terms = await makeTerms(fixture, { gasAmount: GAS, ...change });
      expect(await router.vaultOf(terms)).to.not.equal(base);
    }
  });

  it("rejects replay of the same nonce with NothingToSweep", async () => {
    const fixture = await loadFixture(fixtureX402);

    const { router, token } = fixture;
    const terms = await makeTerms(fixture);
    const auth = await makeAuth(fixture.payer.address, 100n * ONE_USDC);
    await token.mint(fixture.payer.address, 200n * ONE_USDC);
    await settle(fixture, terms, auth);
    const vault = await vaultAt(fixture, await router.vaultOf(terms));
    await expect(settle(fixture, terms, auth)).to.be.revertedWithCustomError(
      vault,
      "NothingToSweep",
    );
    expect(await token.balanceOf(fixture.payer.address)).to.equal(100n * ONE_USDC);
  });

  it("rejects an expired authorization", async () => {
    const fixture = await loadFixture(fixtureX402);

    const { token } = fixture;
    const terms = await makeTerms(fixture);
    const auth = await makeAuth(fixture.payer.address, ONE_USDC);
    await token.mint(fixture.payer.address, ONE_USDC);
    await networkHelpers.time.increase(61);
    await expect(settle(fixture, terms, auth)).to.be.revertedWith(
      "FiatTokenV2: authorization is expired",
    );
  });

  it("rejects invalid terms", async () => {
    const fixture = await loadFixture(fixtureX402);

    const { router } = fixture;
    const auth = await makeAuth(fixture.payer.address, ONE_USDC);
    const bad: Record<string, any>[] = [
      { feeBps: 501 },
      { provider: ethers.ZeroAddress },
      { treasury: ethers.ZeroAddress },
      { gasReserve: ethers.ZeroAddress },
    ];
    const terms0 = await makeTerms(fixture);
    bad.push({ provider: terms0.treasury, treasury: terms0.treasury });
    bad.push({ gasReserve: terms0.provider });
    bad.push({ gasReserve: terms0.treasury });
    for (const change of bad) {
      const terms = await makeTerms(fixture, change);
      await expect(
        router
          .connect(fixture.facilitator)
          .settle(terms, await fixture.token.getAddress(), auth, "0x" + "00".repeat(65)),
      ).to.be.revertedWithCustomError(router, "InvalidTerms");
    }
  });

  it("a caller cannot change the terms the payer signed", async () => {
    const fixture = await loadFixture(fixtureX402);

    const { token } = fixture;
    const terms = await makeTerms(fixture);
    const auth = await makeAuth(fixture.payer.address, 100n * ONE_USDC);
    const vault = await fixture.router.vaultOf(terms);
    const sig = await signAuth(fixture, vault, auth);
    await token.mint(fixture.payer.address, 100n * ONE_USDC);
    const tampered = { ...terms, provider: ethers.Wallet.createRandom().address };
    await expect(
      fixture.router
        .connect(fixture.facilitator)
        .settle(tampered, await token.getAddress(), auth, sig),
    ).to.be.revertedWith("FiatTokenV2: invalid signature");
    expect(await token.balanceOf(fixture.payer.address)).to.equal(100n * ONE_USDC);
  });

  it("rejects a payment that only covers the network cost", async () => {
    const fixture = await loadFixture(fixtureX402);

    const { router, token } = fixture;
    const terms = await makeTerms(fixture, { gasAmount: GAS });
    const auth = await makeAuth(fixture.payer.address, GAS);
    await token.mint(fixture.payer.address, GAS);
    await expect(settle(fixture, terms, auth))
      .to.be.revertedWithCustomError(router, "UnexpectedAmount")
      .withArgs(GAS, GAS);
    expect(await token.balanceOf(fixture.payer.address)).to.equal(GAS);
  });

  it("refuses a rate that rounds to no fee, accepts the exact minimum", async () => {
    const fixture = await loadFixture(fixtureX402);

    const { router, token, treasury } = fixture;
    const terms = await makeTerms(fixture, { feeBps: 100 });
    const vault = await vaultAt(fixture, await router.vaultOf(terms));
    const tooSmall = await makeAuth(fixture.payer.address, 99n);
    await token.mint(fixture.payer.address, 199n);
    await expect(settle(fixture, terms, tooSmall)).to.be.revertedWithCustomError(
      vault,
      "FeeRoundsToZero",
    );
    const exact = await makeAuth(fixture.payer.address, 100n);
    await settle(fixture, terms, exact);
    expect(await token.balanceOf(await treasury.getAddress())).to.equal(1n);
  });

  it("a blocked treasury reverts the whole payment and leaves the payer whole", async () => {
    const fixture = await loadFixture(fixtureX402);

    const { token } = fixture;
    const terms = await makeTerms(fixture);
    const auth = await makeAuth(fixture.payer.address, 100n * ONE_USDC);
    await token.mint(fixture.payer.address, 100n * ONE_USDC);
    await token.setBlocked(await fixture.treasury.getAddress(), true);
    await expect(settle(fixture, terms, auth)).to.be.revertedWith(
      "Blacklistable: account is blacklisted",
    );
    expect(await token.balanceOf(fixture.payer.address)).to.equal(100n * ONE_USDC);
  });

  it("only the router can distribute", async () => {
    const fixture = await loadFixture(fixtureX402);

    const { router, token, attacker } = fixture;
    const terms = await makeTerms(fixture);
    const vault = await router.vaultOf(terms);
    await token.mint(vault, 100n * ONE_USDC);
    await router.connect(fixture.facilitator).sweep(terms, await token.getAddress());
    await token.mint(vault, 100n * ONE_USDC);
    const vaultContract = await vaultAt(fixture, vault);
    await expect(
      vaultContract.connect(attacker).distribute(await token.getAddress(), 1n),
    ).to.be.revertedWithCustomError(vaultContract, "OnlyRouter");
  });

  it("settle leaves an unrelated vault balance alone", async () => {
    const fixture = await loadFixture(fixtureX402);

    const { router, token, provider, treasury } = fixture;
    const terms = await makeTerms(fixture);
    const vault = await router.vaultOf(terms);
    await token.mint(vault, 7n);
    const auth = await makeAuth(fixture.payer.address, 100n * ONE_USDC);
    await token.mint(fixture.payer.address, 100n * ONE_USDC);
    await settle(fixture, terms, auth);
    expect(await token.balanceOf(await provider.getAddress())).to.equal(99n * ONE_USDC);
    expect(await token.balanceOf(await treasury.getAddress())).to.equal(ONE_USDC);
    expect(await token.balanceOf(vault)).to.equal(7n);
  });
});

describe("X402FeeRouter — sweeps after a direct submission", () => {
  it("sweeps a direct transfer under the same terms, then has nothing left", async () => {
    const fixture = await loadFixture(fixtureX402);

    const { router, token, provider, treasury } = fixture;
    const terms = await makeTerms(fixture, { feeBps: 500 });
    const vault = await router.vaultOf(terms);
    const auth = await makeAuth(fixture.payer.address, 100n * ONE_USDC);
    const sig = await signAuth(fixture, vault, auth);
    await token.mint(fixture.payer.address, 100n * ONE_USDC);
    await token
      .connect(fixture.facilitator)
      .transferWithAuthorization(
        auth.from,
        vault,
        auth.value,
        auth.validAfter,
        auth.validBefore,
        auth.nonce,
        sig,
      );

    await router.connect(fixture.facilitator).sweep(terms, await token.getAddress());
    expect(await token.balanceOf(await provider.getAddress())).to.equal(95n * ONE_USDC);
    expect(await token.balanceOf(await treasury.getAddress())).to.equal(5n * ONE_USDC);
    const vaultContract = await vaultAt(fixture, vault);
    await expect(
      router.connect(fixture.facilitator).sweep(terms, await token.getAddress()),
    ).to.be.revertedWithCustomError(vaultContract, "NothingToSweep");
  });

  it("a late settle sweeps instead of reverting and still pays the network cost", async () => {
    const fixture = await loadFixture(fixtureX402);

    const { router, token, provider, treasury, reserve } = fixture;
    const terms = await makeTerms(fixture, { feeBps: 100, gasAmount: GAS });
    const vault = await router.vaultOf(terms);
    const value = ONE_USDC + GAS;
    const auth = await makeAuth(fixture.payer.address, value);
    const sig = await signAuth(fixture, vault, auth);
    await token.mint(fixture.payer.address, value);
    await token
      .connect(fixture.facilitator)
      .transferWithAuthorization(
        auth.from,
        vault,
        auth.value,
        auth.validAfter,
        auth.validBefore,
        auth.nonce,
        sig,
      );

    await expect(settle(fixture, terms, auth, sig))
      .to.emit(router, "Swept")
      .withArgs(vault, await token.getAddress(), 990_000n, 10_000n, GAS)
      .and.to.emit(router, "GasCollected")
      .withArgs(await reserve.getAddress(), await token.getAddress(), vault, GAS);
    expect(await token.balanceOf(await provider.getAddress())).to.equal(990_000n);
    expect(await token.balanceOf(await treasury.getAddress())).to.equal(10_000n);
    expect(await token.balanceOf(await reserve.getAddress())).to.equal(GAS);
    expect(await token.balanceOf(vault)).to.equal(0n);
  });

  it("takes the network cost once per sweep and never sticks dust", async () => {
    const fixture = await loadFixture(fixtureX402);

    const { router, token, provider, treasury, reserve } = fixture;
    const terms = await makeTerms(fixture, { feeBps: 100, gasAmount: GAS });
    const vault = await router.vaultOf(terms);
    await token.mint(vault, 2_004_000n);
    await router.connect(fixture.facilitator).sweep(terms, await token.getAddress());
    expect(await token.balanceOf(await provider.getAddress())).to.equal(1_981_980n);
    expect(await token.balanceOf(await treasury.getAddress())).to.equal(20_020n);
    expect(await token.balanceOf(await reserve.getAddress())).to.equal(GAS);
    // A balance too small for the network cost carries none and does not get stuck.
    await token.mint(vault, GAS);
    await router.connect(fixture.facilitator).sweep(terms, await token.getAddress());
    expect(await token.balanceOf(await provider.getAddress())).to.equal(1_981_980n + 1_980n);
    expect(await token.balanceOf(vault)).to.equal(0n);
  });
});

describe("X402FeeVault — a blocked side does not hold up the others", () => {
  it("pays the treasury while the provider is blocked, then pays the rest later", async () => {
    const fixture = await loadFixture(fixtureX402);

    const { router, token, provider, treasury } = fixture;
    const terms = await makeTerms(fixture, { feeBps: 100 });
    const vaultAddr = await router.vaultOf(terms);
    const vault = await vaultAt(fixture, vaultAddr);
    const tokenAddr = await token.getAddress();
    await token.mint(vaultAddr, 100n * ONE_USDC);
    await token.setBlocked(await provider.getAddress(), true);

    await expect(router.connect(fixture.facilitator).sweep(terms, tokenAddr))
      .to.emit(vault, "PayoutDeferred")
      .withArgs(tokenAddr, await provider.getAddress(), 99n * ONE_USDC);
    expect(await token.balanceOf(await treasury.getAddress())).to.equal(ONE_USDC);
    expect(await vault.providerOwed(tokenAddr)).to.equal(99n * ONE_USDC);

    // Nothing new and still blocked: no progress, and no fee charged twice.
    await expect(
      router.connect(fixture.facilitator).sweep(terms, tokenAddr),
    ).to.be.revertedWithCustomError(vault, "NothingToSweep");

    await token.mint(vaultAddr, 100n * ONE_USDC);
    await router.connect(fixture.facilitator).sweep(terms, tokenAddr);
    expect(await token.balanceOf(await treasury.getAddress())).to.equal(2n * ONE_USDC);

    await token.setBlocked(await provider.getAddress(), false);
    await router.connect(fixture.facilitator).sweep(terms, tokenAddr);
    expect(await token.balanceOf(await provider.getAddress())).to.equal(198n * ONE_USDC);
    expect(await vault.providerOwed(tokenAddr)).to.equal(0n);
  });

  it("a blocked reserve is paid and recorded later", async () => {
    const fixture = await loadFixture(fixtureX402);

    const { router, token, provider, treasury, reserve } = fixture;
    const terms = await makeTerms(fixture, { feeBps: 100, gasAmount: GAS });
    const vaultAddr = await router.vaultOf(terms);
    const vault = await vaultAt(fixture, vaultAddr);
    const tokenAddr = await token.getAddress();
    await token.mint(vaultAddr, ONE_USDC + GAS);
    await token.setBlocked(await reserve.getAddress(), true);

    await expect(router.connect(fixture.facilitator).sweep(terms, tokenAddr)).to.not.emit(
      router,
      "GasCollected",
    );
    expect(await token.balanceOf(await provider.getAddress())).to.equal(990_000n);
    expect(await token.balanceOf(await treasury.getAddress())).to.equal(10_000n);
    expect(await vault.reserveOwed(tokenAddr)).to.equal(GAS);

    await token.setBlocked(await reserve.getAddress(), false);
    await token.mint(vaultAddr, ONE_USDC + GAS);
    await expect(router.connect(fixture.facilitator).sweep(terms, tokenAddr))
      .to.emit(router, "GasCollected")
      .withArgs(await reserve.getAddress(), tokenAddr, vaultAddr, 4_000n);
    expect(await token.balanceOf(await reserve.getAddress())).to.equal(4_000n);
    expect(await token.balanceOf(vaultAddr)).to.equal(0n);
  });
});

describe("X402FeeVault — split math", () => {
  it("price is gross minus gas, fee rounds down, parts sum to gross", async () => {
    const fixture = await loadFixture(fixtureX402);
    const impl = await fixture.router.VAULT_IMPLEMENTATION();
    const vault = await vaultAt(fixture, impl);
    const cases: [bigint, number, bigint][] = [
      [1_002_000n, 100, 2_000n],
      [1_000_000n, 500, 0n],
      [1_000_000n, 0, 0n],
      [99n, 100, 0n],
      [2_000n, 100, 2_000n],
      [1_500n, 250, 10_000n],
    ];
    for (const [gross, bps, gas] of cases) {
      const [p, f, g] = await vault.split(gross, bps, gas);
      const expectedGas = gross > gas ? gas : 0n;
      const price = gross - expectedGas;
      expect(g).to.equal(expectedGas);
      expect(f).to.equal((price * BigInt(bps)) / 10_000n);
      expect(p + f + g).to.equal(gross);
    }
  });
});

describe("GasReserve", () => {
  it("the owner withdraws by hand", async () => {
    const fixture = await loadFixture(fixtureX402);
    const { gasReserve, token, owner, attacker } = fixture;
    const tokenAddr = await token.getAddress();
    await token.mint(await gasReserve.getAddress(), 5_000n);
    const to = await attacker.getAddress();
    await expect(gasReserve.connect(owner).withdraw(tokenAddr, to, 3_000n))
      .to.emit(gasReserve, "Withdrawn")
      .withArgs(tokenAddr, to, 3_000n);
    expect(await token.balanceOf(to)).to.equal(3_000n);
    expect(await token.balanceOf(await gasReserve.getAddress())).to.equal(2_000n);
  });

  it("nobody else withdraws", async () => {
    const fixture = await loadFixture(fixtureX402);
    const { gasReserve, token, attacker } = fixture;
    await expect(
      gasReserve
        .connect(attacker)
        .withdraw(await token.getAddress(), await attacker.getAddress(), 1n),
    ).to.be.revertedWithCustomError(gasReserve, "OwnableUnauthorizedAccount");
  });

  it("a zero recipient is refused", async () => {
    const fixture = await loadFixture(fixtureX402);
    const { gasReserve, token, owner } = fixture;
    await expect(
      gasReserve.connect(owner).withdraw(await token.getAddress(), ethers.ZeroAddress, 1n),
    ).to.be.revertedWithCustomError(gasReserve, "ZeroAddress");
  });
});

describe("GasTank", () => {
  async function fund(fixture: X402Fixture, amount: bigint) {
    return await fixture.owner.sendTransaction({
      to: await fixture.gasTank.getAddress(),
      value: amount,
    });
  }

  it("records funding by plain transfer", async () => {
    const fixture = await loadFixture(fixtureX402);
    const { gasTank, owner } = fixture;
    await expect(fund(fixture, ethers.parseEther("10")))
      .to.emit(gasTank, "Funded")
      .withArgs(await owner.getAddress(), ethers.parseEther("10"));
    expect(await ethers.provider.getBalance(await gasTank.getAddress())).to.equal(
      ethers.parseEther("10"),
    );
  });

  it("anyone can top the relayer up to its target", async () => {
    const fixture = await loadFixture(fixtureX402);
    const { gasTank, relayer, attacker } = fixture;
    await fund(fixture, ethers.parseEther("10"));
    await networkHelpers.setBalance(await relayer.getAddress(), ethers.parseEther("0.4"));
    await expect(gasTank.connect(attacker).refill())
      .to.emit(gasTank, "Refilled")
      .withArgs(await relayer.getAddress(), ethers.parseEther("2.6"));
    expect(await ethers.provider.getBalance(await relayer.getAddress())).to.equal(
      ethers.parseEther("3"),
    );
  });

  it("no refill while the relayer has enough", async () => {
    const fixture = await loadFixture(fixtureX402);
    const { gasTank, relayer } = fixture;
    await fund(fixture, ethers.parseEther("10"));
    await networkHelpers.setBalance(await relayer.getAddress(), ethers.parseEther("1"));
    expect(await gasTank.refillAmount()).to.equal(0n);
    await expect(gasTank.refill()).to.be.revertedWithCustomError(gasTank, "NothingToRefill");
  });

  it("a stolen key gets at most the daily limit, reset the next day", async () => {
    const fixture = await loadFixture(fixtureX402);
    const { gasTank, relayer } = fixture;
    await fund(fixture, ethers.parseEther("100"));
    await gasTank.refill();
    await networkHelpers.setBalance(await relayer.getAddress(), 0n);
    expect(await gasTank.connect(fixture.attacker).refill.staticCall()).to.equal(
      ethers.parseEther("2"),
    );
    await gasTank.connect(fixture.attacker).refill();
    await networkHelpers.setBalance(await relayer.getAddress(), 0n);
    await expect(gasTank.refill()).to.be.revertedWithCustomError(gasTank, "NothingToRefill");
    expect(await ethers.provider.getBalance(await gasTank.getAddress())).to.equal(
      ethers.parseEther("95"),
    );
    await networkHelpers.time.increase(86_400);
    expect(await gasTank.refill.staticCall()).to.equal(ethers.parseEther("3"));
  });

  it("an almost empty tank gives what it has", async () => {
    const fixture = await loadFixture(fixtureX402);
    const { gasTank } = fixture;
    await fund(fixture, ethers.parseEther("0.5"));
    expect(await gasTank.refill.staticCall()).to.equal(ethers.parseEther("0.5"));
    await gasTank.refill();
    await expect(gasTank.refill()).to.be.revertedWithCustomError(gasTank, "NothingToRefill");
  });

  it("a zero daily limit stops refills also within the day", async () => {
    const fixture = await loadFixture(fixtureX402);
    const { gasTank, owner, relayer } = fixture;
    await fund(fixture, ethers.parseEther("10"));
    await gasTank.refill();
    await networkHelpers.setBalance(await relayer.getAddress(), 0n);
    await gasTank.connect(owner).setLimits(ethers.parseEther("1"), ethers.parseEther("3"), 0n);
    await expect(gasTank.refill()).to.be.revertedWithCustomError(gasTank, "NothingToRefill");
  });

  it("the admin withdraws, nobody else manages", async () => {
    const fixture = await loadFixture(fixtureX402);
    const { gasTank, owner, relayer, attacker } = fixture;
    await fund(fixture, ethers.parseEther("10"));
    await gasTank.connect(owner).withdraw(await attacker.getAddress(), ethers.parseEther("10"));
    expect(await ethers.provider.getBalance(await attacker.getAddress())).to.be.greaterThan(
      ethers.parseEther("10"),
    );
    await fund(fixture, ethers.parseEther("1"));
    await expect(
      gasTank.connect(relayer).withdraw(await relayer.getAddress(), ethers.parseEther("1")),
    ).to.be.revertedWithCustomError(gasTank, "OwnableUnauthorizedAccount");
    await expect(
      gasTank.connect(relayer).setRelayer(await attacker.getAddress()),
    ).to.be.revertedWithCustomError(gasTank, "OwnableUnauthorizedAccount");
    await expect(gasTank.connect(relayer).setLimits(1n, 1n, 1n)).to.be.revertedWithCustomError(
      gasTank,
      "OwnableUnauthorizedAccount",
    );
  });

  it("refuses mistakes", async () => {
    const fixture = await loadFixture(fixtureX402);
    const { gasTank, owner } = fixture;
    await expect(
      gasTank.connect(owner).setRelayer(ethers.ZeroAddress),
    ).to.be.revertedWithCustomError(gasTank, "ZeroAddress");
    await expect(
      gasTank.connect(owner).withdraw(ethers.ZeroAddress, 0n),
    ).to.be.revertedWithCustomError(gasTank, "ZeroAddress");
    await expect(
      gasTank.connect(owner).setLimits(0n, ethers.parseEther("1"), 1n),
    ).to.be.revertedWithCustomError(gasTank, "InvalidLimits");
    await expect(
      gasTank.connect(owner).setLimits(ethers.parseEther("2"), ethers.parseEther("1"), 1n),
    ).to.be.revertedWithCustomError(gasTank, "InvalidLimits");
  });
});
