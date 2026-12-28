// SPDX-License-Identifier: MIT
pragma solidity 0.8.35;

import { Test, Vm } from "forge-std/Test.sol";
import { X402FeeRouter } from "../contracts/X402FeeRouter.sol";
import { X402FeeVault } from "../contracts/X402FeeVault.sol";
import { MockUSD3009 } from "../contracts/mocks/MockUSD3009.sol";
import {
    InvalidTerms,
    UnexpectedAmount,
    NothingToSweep,
    OnlyRouter,
    FeeRoundsToZero
} from "../contracts/errors/Errors.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { MessageHashUtils } from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

/// @title X402FeeRouter and X402FeeVault tests
contract X402FeeRouterTest is Test {
    uint256 internal constant PAYER_KEY = 0xA11CE;
    address internal constant PROVIDER = address(0xB0B);
    address internal constant TREASURY = address(0xFEE);
    address internal constant RESERVE = address(0x6A5);

    X402FeeRouter internal router;
    MockUSD3009 internal token;
    address internal payer;

    function setUp() public {
        vm.warp(1_800_000_000);
        router = new X402FeeRouter();
        token = new MockUSD3009();
        payer = vm.addr(PAYER_KEY);
    }

    function _terms(uint16 _bps) internal pure returns (X402FeeRouter.Terms memory) {
        return X402FeeRouter.Terms(PROVIDER, TREASURY, RESERVE, _bps, 0, bytes32(uint256(1)));
    }

    function _auth(uint256 _value, bytes32 _nonce) internal view returns (X402FeeRouter.Authorization memory) {
        return X402FeeRouter.Authorization(payer, _value, 0, block.timestamp + 60, _nonce);
    }

    function _sign(address _to, X402FeeRouter.Authorization memory _a) internal view returns (bytes memory) {
        bytes32 structHash = keccak256(
            abi.encode(
                token.TRANSFER_WITH_AUTHORIZATION_TYPEHASH(),
                _a.from,
                _to,
                _a.value,
                _a.validAfter,
                _a.validBefore,
                _a.nonce
            )
        );
        return _signStruct(structHash);
    }

    function _signStruct(bytes32 _structHash) internal view returns (bytes memory) {
        (, string memory name, string memory version, uint256 chainId, address verifying, , ) = token.eip712Domain();
        bytes32 domain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256(bytes(name)),
                keccak256(bytes(version)),
                chainId,
                verifying
            )
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(PAYER_KEY, MessageHashUtils.toTypedDataHash(domain, _structHash));
        return abi.encodePacked(r, s, v);
    }

    // 1 USDC at 5 / 2.5 / 1 / 0 percent: the payer always pays exactly 1 USDC.
    function test_feeIsDeductedFromTheGrossAmount() public {
        _pay(500, 1e6, 950_000, 50_000);
        _pay(250, 1e6, 975_000, 25_000);
        _pay(100, 1e6, 990_000, 10_000);
        _pay(0, 1e6, 1e6, 0);
    }

    function _pay(uint16 _bps, uint256 _total, uint256 _provider, uint256 _fee) internal {
        X402FeeRouter.Terms memory t = _terms(_bps);
        address vault = router.vaultOf(t);
        token.mint(payer, _total);
        uint256 p0 = token.balanceOf(PROVIDER);
        uint256 f0 = token.balanceOf(TREASURY);
        X402FeeRouter.Authorization memory a = _auth(_total, bytes32(uint256(_bps) + 1));
        router.settle(t, address(token), a, _sign(vault, a));
        assertEq(token.balanceOf(PROVIDER) - p0, _provider);
        assertEq(token.balanceOf(TREASURY) - f0, _fee);
        assertEq(token.balanceOf(vault), 0);
        assertEq(token.balanceOf(address(router)), 0);
        assertEq(token.balanceOf(payer), 0);
    }

    function testFuzz_splitDeductsTheFeeRoundedDown(uint128 _gross, uint16 _bps, uint128 _gas) public view {
        uint256 bps = _bps % 501;
        (uint256 p, uint256 f, uint256 g) = X402FeeVault(router.VAULT_IMPLEMENTATION()).split(_gross, bps, _gas);
        assertEq(g, _gross > _gas ? _gas : 0);
        assertEq(f, ((uint256(_gross) - g) * bps) / 10_000);
        assertEq(p + f + g, _gross);
    }

    function test_vaultAddressCommitsToEveryTerm() public view {
        X402FeeRouter.Terms memory t = _terms(100);
        address base = router.vaultOf(t);
        t.feeBps = 101;
        require(router.vaultOf(t) != base, "bps");
        t = _terms(100);
        t.provider = address(1);
        require(router.vaultOf(t) != base, "provider");
        t = _terms(100);
        t.treasury = address(1);
        require(router.vaultOf(t) != base, "treasury");
        t = _terms(100);
        t.gasReserve = address(1);
        require(router.vaultOf(t) != base, "reserve");
        t = _terms(100);
        t.policyId = bytes32(uint256(2));
        require(router.vaultOf(t) != base, "policy");
        t = _terms(100);
        t.gasAmount = 1;
        require(router.vaultOf(t) != base, "gas");
    }

    // Price 1 USDC + 0.002 network cost: the merchant's share does not depend on the network cost.
    function test_payerRefundsTheNetworkCostOnTopOfThePrice() public {
        X402FeeRouter.Terms memory t = _terms(100);
        t.gasAmount = 2_000;
        address vault = router.vaultOf(t);
        X402FeeRouter.Authorization memory a = _auth(1_002_000, bytes32(uint256(30)));
        token.mint(payer, 1_002_000);
        vm.expectEmit(address(router));
        emit X402FeeRouter.GasCollected(RESERVE, address(token), vault, 2_000);
        (uint256 p, uint256 f, uint256 g) = router.settle(t, address(token), a, _sign(vault, a));
        assertEq(p, 990_000);
        assertEq(f, 10_000);
        assertEq(g, 2_000);
        assertEq(token.balanceOf(PROVIDER), 990_000);
        assertEq(token.balanceOf(TREASURY), 10_000);
        assertEq(token.balanceOf(RESERVE), 2_000);
        assertEq(token.balanceOf(payer), 0);
        assertEq(token.balanceOf(vault), 0);
    }

    function test_callerCannotRaiseTheNetworkCost() public {
        X402FeeRouter.Terms memory t = _terms(100);
        t.gasAmount = 2_000;
        X402FeeRouter.Authorization memory a = _auth(1_002_000, bytes32(uint256(31)));
        bytes memory sig = _sign(router.vaultOf(t), a);
        token.mint(payer, 1_002_000);
        t.gasAmount = 500_000;
        vm.expectRevert(bytes("FiatTokenV2: invalid signature"));
        router.settle(t, address(token), a, sig);
        assertEq(token.balanceOf(payer), 1_002_000);
    }

    function test_aPaymentThatOnlyCoversTheNetworkCostReverts() public {
        X402FeeRouter.Terms memory t = _terms(100);
        t.gasAmount = 2_000;
        X402FeeRouter.Authorization memory a = _auth(2_000, bytes32(uint256(32)));
        bytes memory sig = _sign(router.vaultOf(t), a);
        token.mint(payer, 2_000);
        vm.expectRevert(abi.encodeWithSelector(UnexpectedAmount.selector, 2_000, 2_000));
        router.settle(t, address(token), a, sig);
        assertEq(token.balanceOf(payer), 2_000);
    }

    // Two direct transfers swept together refund one network cost; dust refunds none and is not stuck.
    function test_sweepTakesTheNetworkCostOnceAndNeverSticks() public {
        X402FeeRouter.Terms memory t = _terms(100);
        t.gasAmount = 2_000;
        address vault = router.vaultOf(t);
        token.mint(vault, 2_004_000);
        router.sweep(t, address(token));
        assertEq(token.balanceOf(PROVIDER), 1_981_980);
        assertEq(token.balanceOf(TREASURY), 20_020);
        assertEq(token.balanceOf(RESERVE), 2_000);
        token.mint(vault, 2_000);
        router.sweep(t, address(token));
        assertEq(token.balanceOf(PROVIDER), 1_981_980 + 1_980);
        assertEq(token.balanceOf(vault), 0);
    }

    function test_callerCannotChangeTerms() public {
        X402FeeRouter.Terms memory t = _terms(100);
        X402FeeRouter.Authorization memory a = _auth(100e6, bytes32(uint256(7)));
        bytes memory sig = _sign(router.vaultOf(t), a);
        token.mint(payer, 100e6);
        t.provider = address(0xBAD);
        vm.expectRevert(bytes("FiatTokenV2: invalid signature"));
        router.settle(t, address(token), a, sig);
        assertEq(token.balanceOf(payer), 100e6);
    }

    function test_replayReverts() public {
        X402FeeRouter.Terms memory t = _terms(100);
        X402FeeRouter.Authorization memory a = _auth(100e6, bytes32(uint256(8)));
        bytes memory sig = _sign(router.vaultOf(t), a);
        token.mint(payer, 200e6);
        router.settle(t, address(token), a, sig);
        vm.expectRevert(NothingToSweep.selector);
        router.settle(t, address(token), a, sig);
        assertEq(token.balanceOf(payer), 100e6);
    }

    function test_expiredReverts() public {
        X402FeeRouter.Terms memory t = _terms(100);
        X402FeeRouter.Authorization memory a = _auth(100e6, bytes32(uint256(9)));
        bytes memory sig = _sign(router.vaultOf(t), a);
        token.mint(payer, 100e6);
        vm.warp(block.timestamp + 61);
        vm.expectRevert(bytes("FiatTokenV2: authorization is expired"));
        router.settle(t, address(token), a, sig);
    }

    // A third party submits the bare authorization to the token first.
    function test_directSubmissionIsSweptUnderTheSameTerms() public {
        X402FeeRouter.Terms memory t = _terms(500);
        _submitDirectly(t, 100e6, bytes32(uint256(10)));
        router.sweep(t, address(token));
        assertEq(token.balanceOf(PROVIDER), 95e6);
        assertEq(token.balanceOf(TREASURY), 5e6);
        vm.expectRevert(NothingToSweep.selector);
        router.sweep(t, address(token));
    }

    // Our own transaction then still pays everybody, network cost included.
    function test_settleAfterADirectSubmissionPaysOutInsteadOfReverting() public {
        X402FeeRouter.Terms memory t = _terms(100);
        t.gasAmount = 2_000;
        (X402FeeRouter.Authorization memory a, bytes memory sig) = _submitDirectly(t, 1_002_000, bytes32(uint256(40)));
        address vault = router.vaultOf(t);
        vm.expectEmit(address(router));
        emit X402FeeRouter.Swept(vault, address(token), 990_000, 10_000, 2_000);
        vm.expectEmit(address(router));
        emit X402FeeRouter.GasCollected(RESERVE, address(token), vault, 2_000);
        router.settle(t, address(token), a, sig);
        assertEq(token.balanceOf(PROVIDER), 990_000);
        assertEq(token.balanceOf(TREASURY), 10_000);
        assertEq(token.balanceOf(RESERVE), 2_000);
        assertEq(token.balanceOf(vault), 0);
        assertEq(token.balanceOf(payer), 0);
    }

    function test_settleOfACancelledAuthorizationReverts() public {
        X402FeeRouter.Terms memory t = _terms(100);
        X402FeeRouter.Authorization memory a = _auth(100e6, bytes32(uint256(41)));
        bytes memory sig = _sign(router.vaultOf(t), a);
        token.mint(payer, 100e6);
        bytes32 structHash = keccak256(abi.encode(token.CANCEL_AUTHORIZATION_TYPEHASH(), payer, a.nonce));
        token.cancelAuthorization(payer, a.nonce, _signStruct(structHash));
        vm.expectRevert(NothingToSweep.selector);
        router.settle(t, address(token), a, sig);
        assertEq(token.balanceOf(payer), 100e6);
    }

    // ── A blocked side does not hold up the other ──────────────────────────────

    function test_sweepPaysTheTreasuryWhileTheProviderIsBlocked() public {
        X402FeeRouter.Terms memory t = _terms(100);
        X402FeeVault vault = X402FeeVault(router.vaultOf(t));
        token.mint(address(vault), 100e6);
        token.setBlocked(PROVIDER, true);
        vm.expectEmit(address(vault));
        emit X402FeeVault.PayoutDeferred(address(token), PROVIDER, 99e6);
        router.sweep(t, address(token));
        assertEq(token.balanceOf(TREASURY), 1e6);
        assertEq(vault.providerOwed(IERC20(address(token))), 99e6);

        // Still blocked and nothing new: no progress, and the owed share is not charged a fee again.
        vm.expectRevert(NothingToSweep.selector);
        router.sweep(t, address(token));

        token.mint(address(vault), 100e6);
        router.sweep(t, address(token));
        assertEq(token.balanceOf(TREASURY), 2e6);

        token.setBlocked(PROVIDER, false);
        router.sweep(t, address(token));
        assertEq(token.balanceOf(PROVIDER), 198e6);
        assertEq(token.balanceOf(TREASURY), 2e6);
        assertEq(vault.providerOwed(IERC20(address(token))), 0);
    }

    function test_sweepPaysTheProviderWhileTheTreasuryIsBlocked() public {
        X402FeeRouter.Terms memory t = _terms(100);
        t.gasAmount = 2_000;
        X402FeeVault vault = X402FeeVault(router.vaultOf(t));
        token.mint(address(vault), 1_002_000);
        token.setBlocked(TREASURY, true);
        router.sweep(t, address(token));
        assertEq(token.balanceOf(PROVIDER), 990_000);
        assertEq(vault.treasuryOwed(IERC20(address(token))), 10_000);
        token.setBlocked(TREASURY, false);
        router.sweep(t, address(token));
        assertEq(token.balanceOf(TREASURY), 10_000);
        assertEq(token.balanceOf(RESERVE), 2_000);
        assertEq(token.balanceOf(address(vault)), 0);
    }

    // `GasCollected` states what arrived, when it arrived: nothing while blocked, everything later.
    function test_aBlockedReserveIsPaidAndRecordedLater() public {
        X402FeeRouter.Terms memory t = _terms(100);
        t.gasAmount = 2_000;
        address vault = router.vaultOf(t);
        token.mint(vault, 1_002_000);
        token.setBlocked(RESERVE, true);
        vm.recordLogs();
        router.sweep(t, address(token));
        assertEq(_collected(), 0);
        assertEq(token.balanceOf(PROVIDER), 990_000);
        assertEq(token.balanceOf(TREASURY), 10_000);
        assertEq(X402FeeVault(vault).reserveOwed(IERC20(address(token))), 2_000);

        token.setBlocked(RESERVE, false);
        token.mint(vault, 1_002_000);
        vm.recordLogs();
        router.sweep(t, address(token));
        assertEq(_collected(), 4_000);
        assertEq(token.balanceOf(RESERVE), 4_000);
        assertEq(token.balanceOf(vault), 0);
    }

    function _collected() internal returns (uint256 sum) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i = 0; i < logs.length; ++i)
            if (logs[i].topics[0] == X402FeeRouter.GasCollected.selector) sum += abi.decode(logs[i].data, (uint256));
    }

    function test_settleDoesNotSpendAnOwedShare() public {
        X402FeeRouter.Terms memory t = _terms(100);
        address vault = router.vaultOf(t);
        token.mint(vault, 100e6);
        token.setBlocked(PROVIDER, true);
        router.sweep(t, address(token));
        token.setBlocked(PROVIDER, false);
        X402FeeRouter.Authorization memory a = _auth(100e6, bytes32(uint256(42)));
        token.mint(payer, 100e6);
        router.settle(t, address(token), a, _sign(vault, a));
        assertEq(token.balanceOf(vault), 99e6);
        assertEq(token.balanceOf(PROVIDER), 99e6);
    }

    function test_issuerSeizureOfAnOwedShareDoesNotFreezeTheVault() public {
        X402FeeRouter.Terms memory t = _terms(100);
        address vault = router.vaultOf(t);
        token.mint(vault, 100e6);
        token.setBlocked(PROVIDER, true);
        router.sweep(t, address(token));
        deal(address(token), vault, 0);
        token.setBlocked(PROVIDER, false);
        token.mint(vault, 10e6);
        router.sweep(t, address(token));
        assertEq(token.balanceOf(vault), 0);
        assertEq(token.balanceOf(PROVIDER) + token.balanceOf(TREASURY), 11e6);
        token.mint(vault, 100e6);
        router.sweep(t, address(token));
        assertEq(token.balanceOf(vault), 0);
    }

    // ── A stated rate is never silently waived ─────────────────────────────────

    function test_settleRefusesARateThatRoundsToNoFee() public {
        X402FeeRouter.Terms memory t = _terms(100);
        X402FeeRouter.Authorization memory a = _auth(99, bytes32(uint256(43)));
        bytes memory sig = _sign(router.vaultOf(t), a);
        token.mint(payer, 199);
        vm.expectRevert(FeeRoundsToZero.selector);
        router.settle(t, address(token), a, sig);
        assertEq(token.balanceOf(payer), 199);

        a = _auth(100, bytes32(uint256(44)));
        router.settle(t, address(token), a, _sign(router.vaultOf(t), a));
        assertEq(token.balanceOf(TREASURY), 1);
    }

    function testFuzz_nothingIsLostWhateverIsBlocked(uint96[6] calldata _in, uint8[6] calldata _block) public {
        vm.recordLogs();
        X402FeeRouter.Terms memory t = _terms(137);
        t.gasAmount = 2_000;
        address vault = router.vaultOf(t);
        uint256 total;
        for (uint256 i = 0; i < _in.length; ++i) {
            token.mint(vault, _in[i]);
            total += _in[i];
            token.setBlocked(PROVIDER, _block[i] & 1 == 1);
            token.setBlocked(TREASURY, _block[i] & 2 == 2);
            token.setBlocked(RESERVE, _block[i] & 4 == 4);
            try router.sweep(t, address(token)) {} catch {}
            assertEq(token.balanceOf(vault) + _paidOut(), total);
        }
        token.setBlocked(PROVIDER, false);
        token.setBlocked(TREASURY, false);
        token.setBlocked(RESERVE, false);
        if (token.balanceOf(vault) > 0) router.sweep(t, address(token));
        assertEq(token.balanceOf(vault), 0);
        assertEq(_paidOut(), total);
        assertLe(token.balanceOf(TREASURY), (total * 137) / 10_000);
        // At most one network cost per payment, and the events tell exactly what arrived.
        assertLe(token.balanceOf(RESERVE), _in.length * 2_000);
        assertEq(_collected(), token.balanceOf(RESERVE));
    }

    function _paidOut() internal view returns (uint256) {
        return token.balanceOf(PROVIDER) + token.balanceOf(TREASURY) + token.balanceOf(RESERVE);
    }

    function _submitDirectly(
        X402FeeRouter.Terms memory _t,
        uint256 _value,
        bytes32 _nonce
    ) internal returns (X402FeeRouter.Authorization memory a, bytes memory sig) {
        address vault = router.vaultOf(_t);
        a = _auth(_value, _nonce);
        sig = _sign(vault, a);
        token.mint(payer, _value);
        token.transferWithAuthorization(a.from, vault, a.value, a.validAfter, a.validBefore, a.nonce, sig);
    }

    function test_settleLeavesAnUnrelatedVaultBalanceAlone() public {
        X402FeeRouter.Terms memory t = _terms(100);
        address vault = router.vaultOf(t);
        token.mint(vault, 7);
        _settleOnly(t, vault);
    }

    function _settleOnly(X402FeeRouter.Terms memory _t, address _vault) internal {
        X402FeeRouter.Authorization memory a = _auth(100e6, bytes32(uint256(20)));
        token.mint(payer, 100e6);
        router.settle(_t, address(token), a, _sign(_vault, a));
        assertEq(token.balanceOf(PROVIDER), 99e6);
        assertEq(token.balanceOf(TREASURY), 1e6);
        assertEq(token.balanceOf(_vault), 7);
    }

    function test_onlyRouterDistributes() public {
        X402FeeRouter.Terms memory t = _terms(100);
        address vault = router.vaultOf(t);
        token.mint(vault, 100e6);
        router.sweep(t, address(token));
        token.mint(vault, 100e6);
        vm.expectRevert(OnlyRouter.selector);
        X402FeeVault(vault).distribute(IERC20(address(token)), 1);
    }

    function test_invalidTermsRevert() public {
        X402FeeRouter.Authorization memory a = _auth(1e6, bytes32(uint256(11)));
        vm.expectRevert(InvalidTerms.selector);
        router.settle(_terms(501), address(token), a, new bytes(65));
        X402FeeRouter.Terms memory t = _terms(1);
        t.provider = address(0);
        vm.expectRevert(InvalidTerms.selector);
        router.settle(t, address(token), a, new bytes(65));
        t = _terms(1);
        t.treasury = PROVIDER;
        vm.expectRevert(InvalidTerms.selector);
        router.settle(t, address(token), a, new bytes(65));
        address[3] memory reserves = [address(0), PROVIDER, TREASURY];
        for (uint256 i = 0; i < reserves.length; ++i) {
            t = _terms(1);
            t.gasReserve = reserves[i];
            vm.expectRevert(InvalidTerms.selector);
            router.settle(t, address(token), a, new bytes(65));
        }
    }

    // Either leg failing must leave the payer whole.
    function test_blockedTreasuryRevertsTheWholePayment() public {
        X402FeeRouter.Terms memory t = _terms(100);
        X402FeeRouter.Authorization memory a = _auth(100e6, bytes32(uint256(12)));
        bytes memory sig = _sign(router.vaultOf(t), a);
        token.mint(payer, 100e6);
        token.setBlocked(TREASURY, true);
        vm.expectRevert(bytes("Blacklistable: account is blacklisted"));
        router.settle(t, address(token), a, sig);
        assertEq(token.balanceOf(payer), 100e6);
        require(!token.authorizationState(payer, a.nonce), "nonce burned");
    }
}
