// SPDX-License-Identifier: MIT
pragma solidity 0.8.35;

import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { Ownable2Step } from "@openzeppelin/contracts/access/Ownable2Step.sol";
import { Address } from "@openzeppelin/contracts/utils/Address.sol";
import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";
import { InvalidLimits, NothingToRefill, ZeroAddress } from "./errors/Errors.sol";

/// @title GasTank
/// @notice Native coin for the x402 relayer. The admins fund it by a plain transfer;
///         anyone may call `refill`, which can only pay the relayer, only up to
///         its target balance and only within a daily limit. A stolen relayer key
///         therefore cannot empty the tank.
contract GasTank is Ownable2Step {
    address public relayer;
    /// @notice A refill is due once the relayer holds less than this.
    uint256 public minBalance;
    uint256 public targetBalance;
    /// @notice Most that leaves for the relayer in one UTC day. Zero stops refills.
    uint256 public dailyLimit;
    uint256 public day;
    uint256 public sentToday;

    event Funded(address indexed from, uint256 amount);
    event Refilled(address indexed relayer, uint256 amount);
    event Withdrawn(address indexed to, uint256 amount);
    event RelayerChanged(address indexed relayer);
    event LimitsChanged(uint256 minBalance, uint256 targetBalance, uint256 dailyLimit);

    constructor(
        address _owner,
        address _relayer,
        uint256 _minBalance,
        uint256 _targetBalance,
        uint256 _dailyLimit
    ) Ownable(_owner) {
        _setRelayer(_relayer);
        _setLimits(_minBalance, _targetBalance, _dailyLimit);
    }

    receive() external payable {
        emit Funded(msg.sender, msg.value);
    }

    /// @notice What `refill` would send now; zero while no refill is due or possible.
    function refillAmount() public view returns (uint256) {
        uint256 balance = relayer.balance;
        if (balance >= minBalance) return 0;
        uint256 sent = _today() == day ? sentToday : 0;
        uint256 left = dailyLimit > sent ? dailyLimit - sent : 0;
        return Math.min(targetBalance - balance, Math.min(left, address(this).balance));
    }

    /// @notice Tops the relayer up. Open to anyone, so that an empty relayer can be rescued.
    function refill() external returns (uint256 amount) {
        amount = refillAmount();
        if (amount == 0) revert NothingToRefill();
        uint256 today = _today();
        if (today != day) {
            day = today;
            sentToday = 0;
        }
        sentToday += amount;
        emit Refilled(relayer, amount);
        Address.sendValue(payable(relayer), amount);
    }

    function setRelayer(address _relayer) external onlyOwner {
        _setRelayer(_relayer);
    }

    function setLimits(uint256 _minBalance, uint256 _targetBalance, uint256 _dailyLimit) external onlyOwner {
        _setLimits(_minBalance, _targetBalance, _dailyLimit);
    }

    function withdraw(address payable _to, uint256 _amount) external onlyOwner {
        if (_to == address(0)) revert ZeroAddress();
        emit Withdrawn(_to, _amount);
        Address.sendValue(_to, _amount);
    }

    function _setRelayer(address _relayer) private {
        if (_relayer == address(0)) revert ZeroAddress();
        relayer = _relayer;
        emit RelayerChanged(_relayer);
    }

    function _setLimits(uint256 _minBalance, uint256 _targetBalance, uint256 _dailyLimit) private {
        if (_minBalance == 0 || _targetBalance < _minBalance) revert InvalidLimits();
        minBalance = _minBalance;
        targetBalance = _targetBalance;
        dailyLimit = _dailyLimit;
        emit LimitsChanged(_minBalance, _targetBalance, _dailyLimit);
    }

    function _today() private view returns (uint256) {
        return block.timestamp / 1 days;
    }
}
