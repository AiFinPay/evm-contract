// SPDX-License-Identifier: MIT
pragma solidity 0.8.35;

import { Test } from "forge-std/Test.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { GasTank } from "../contracts/GasTank.sol";
import { InvalidLimits, NothingToRefill, ZeroAddress } from "../contracts/errors/Errors.sol";

/// @title GasTank tests
contract GasTankTest is Test {
    address internal constant ADMIN = address(0xAD);
    address internal constant RELAYER = address(0x4E1A);
    address internal constant STRANGER = address(0x57);

    GasTank internal tank;

    function setUp() public {
        vm.warp(1_800_000_000);
        tank = new GasTank(ADMIN, RELAYER, 1 ether, 3 ether, 5 ether);
    }

    function _fund(uint256 _amount) internal {
        vm.deal(ADMIN, _amount);
        vm.prank(ADMIN);
        (bool ok, ) = address(tank).call{ value: _amount }("");
        require(ok, "funding failed");
    }

    function test_fundingIsRecorded() public {
        vm.expectEmit(address(tank));
        emit GasTank.Funded(ADMIN, 10 ether);
        _fund(10 ether);
        assertEq(address(tank).balance, 10 ether);
    }

    function test_anyoneCanTopTheRelayerUpToItsTarget() public {
        _fund(10 ether);
        vm.deal(RELAYER, 0.4 ether);
        vm.expectEmit(address(tank));
        emit GasTank.Refilled(RELAYER, 2.6 ether);
        vm.prank(STRANGER);
        assertEq(tank.refill(), 2.6 ether);
        assertEq(RELAYER.balance, 3 ether);
        assertEq(STRANGER.balance, 0);
    }

    function test_noRefillWhileTheRelayerHasEnough() public {
        _fund(10 ether);
        vm.deal(RELAYER, 1 ether);
        assertEq(tank.refillAmount(), 0);
        vm.expectRevert(NothingToRefill.selector);
        tank.refill();
    }

    // A thief who empties the relayer again and again gets one daily limit, not the tank.
    function test_aStolenKeyGetsAtMostTheDailyLimit() public {
        _fund(100 ether);
        tank.refill();
        vm.deal(RELAYER, 0);
        assertEq(tank.refill(), 2 ether);
        vm.deal(RELAYER, 0);
        vm.expectRevert(NothingToRefill.selector);
        tank.refill();
        assertEq(address(tank).balance, 95 ether);
        vm.warp(block.timestamp + 1 days);
        assertEq(tank.refill(), 3 ether);
    }

    function test_anAlmostEmptyTankGivesWhatItHas() public {
        _fund(0.5 ether);
        assertEq(tank.refill(), 0.5 ether);
        vm.expectRevert(NothingToRefill.selector);
        tank.refill();
    }

    function test_zeroLimitStopsRefillsAlsoWithinTheDay() public {
        _fund(10 ether);
        tank.refill();
        vm.deal(RELAYER, 0);
        vm.prank(ADMIN);
        tank.setLimits(1 ether, 3 ether, 0);
        vm.expectRevert(NothingToRefill.selector);
        tank.refill();
    }

    function test_adminWithdraws() public {
        _fund(10 ether);
        vm.prank(ADMIN);
        tank.withdraw(payable(STRANGER), 10 ether);
        assertEq(STRANGER.balance, 10 ether);
    }

    function test_onlyTheOwnerManages() public {
        _fund(1 ether);
        bytes memory denied = abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, RELAYER);
        vm.startPrank(RELAYER);
        vm.expectRevert(denied);
        tank.withdraw(payable(RELAYER), 1 ether);
        vm.expectRevert(denied);
        tank.setRelayer(STRANGER);
        vm.expectRevert(denied);
        tank.setLimits(1, 1, 1);
    }

    function test_mistakesAreRefused() public {
        vm.startPrank(ADMIN);
        vm.expectRevert(ZeroAddress.selector);
        tank.setRelayer(address(0));
        vm.expectRevert(ZeroAddress.selector);
        tank.withdraw(payable(address(0)), 0);
        vm.expectRevert(InvalidLimits.selector);
        tank.setLimits(0, 1, 1);
        vm.expectRevert(InvalidLimits.selector);
        tank.setLimits(2, 1, 1);
    }

    function testFuzz_neverMoreThanTheLimitInADay(uint96 _tank, uint96[8] calldata _left) public {
        vm.deal(address(tank), _tank);
        uint256 sent;
        for (uint256 i = 0; i < _left.length; ++i) {
            vm.deal(RELAYER, _left[i]);
            try tank.refill() returns (uint256 amount) {
                sent += amount;
                assertLe(RELAYER.balance, 3 ether);
            } catch {}
        }
        assertLe(sent, 5 ether);
        assertEq(address(tank).balance + sent, _tank);
    }
}
