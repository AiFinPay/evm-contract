// SPDX-License-Identifier: MIT
pragma solidity 0.8.35;

import { X402FeeRouter } from "../X402FeeRouter.sol";

/// @notice Test-only. Runs the router with itself as a worthless token, then with
///         the real one, so both `Settled` events carry the same payer and nonce.
contract MockX402FakeToken {
    mapping(address => uint256) public balanceOf;

    function authorizationState(address, bytes32) external pure returns (bool) {
        return false;
    }

    function transferWithAuthorization(
        address,
        address to,
        uint256 value,
        uint256,
        uint256,
        bytes32,
        uint8,
        bytes32,
        bytes32
    ) external {
        balanceOf[to] += value;
    }

    function transfer(address, uint256) external pure returns (bool) {
        return true;
    }

    function run(
        X402FeeRouter _router,
        X402FeeRouter.Terms calldata _terms,
        address _token,
        X402FeeRouter.Authorization calldata _auth,
        bytes calldata _signature
    ) external {
        X402FeeRouter.Authorization memory cheap = _auth;
        cheap.value = _terms.gasAmount + 1;
        _router.settle(_terms, address(this), cheap, _signature);
        _router.settle(_terms, _token, _auth, _signature);
    }
}
