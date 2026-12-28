// SPDX-License-Identifier: MIT
pragma solidity 0.8.35;

import { Test } from "forge-std/Test.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { GasReserve } from "../contracts/GasReserve.sol";
import { MockUSD3009 } from "../contracts/mocks/MockUSD3009.sol";
import { ZeroAddress } from "../contracts/errors/Errors.sol";

/// @title GasReserve tests
contract GasReserveTest is Test {
    address internal constant ADMIN = address(0xAD);
    address internal constant STRANGER = address(0x57);

    GasReserve internal reserve;
    MockUSD3009 internal token;

    function setUp() public {
        reserve = new GasReserve(ADMIN);
        token = new MockUSD3009();
        token.mint(address(reserve), 5_000);
    }

    function test_theOwnerWithdrawsByHand() public {
        vm.expectEmit(address(reserve));
        emit GasReserve.Withdrawn(address(token), STRANGER, 3_000);
        vm.prank(ADMIN);
        reserve.withdraw(IERC20(address(token)), STRANGER, 3_000);
        assertEq(token.balanceOf(STRANGER), 3_000);
        assertEq(token.balanceOf(address(reserve)), 2_000);
    }

    function test_nobodyElseWithdraws() public {
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, STRANGER));
        vm.prank(STRANGER);
        reserve.withdraw(IERC20(address(token)), STRANGER, 1);
    }

    function test_zeroRecipientIsRefused() public {
        vm.expectRevert(ZeroAddress.selector);
        vm.prank(ADMIN);
        reserve.withdraw(IERC20(address(token)), address(0), 1);
    }
}
