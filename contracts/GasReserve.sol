// SPDX-License-Identifier: MIT
pragma solidity 0.8.35;

import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { Ownable2Step } from "@openzeppelin/contracts/access/Ownable2Step.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { ZeroAddress } from "./errors/Errors.sol";

/// @title GasReserve
/// @notice Holds the network cost that agents pay in tokens (`gasAmount`). Nothing
///         here is automatic: the money waits until the owner withdraws it. Each
///         arrival is recorded by `X402FeeRouter.GasCollected`, because a token
///         transfer does not call its recipient.
contract GasReserve is Ownable2Step {
    using SafeERC20 for IERC20;

    event Withdrawn(address indexed token, address indexed to, uint256 amount);

    constructor(address _owner) Ownable(_owner) {}

    function withdraw(IERC20 _token, address _to, uint256 _amount) external onlyOwner {
        if (_to == address(0)) revert ZeroAddress();
        emit Withdrawn(address(_token), _to, _amount);
        _token.safeTransfer(_to, _amount);
    }
}
