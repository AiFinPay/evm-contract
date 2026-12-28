// SPDX-License-Identifier: MIT
pragma solidity 0.8.35;

import { Clones } from "@openzeppelin/contracts/proxy/Clones.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";
import { OnlyRouter, FeeRoundsToZero, NothingToSweep } from "./errors/Errors.sol";

/// @title X402FeeVault
/// @notice x402 `payTo` for one immutable set of commercial terms. The terms are
///         the clone's immutable arguments, so they are part of its CREATE2
///         address: a payer who signs a transfer to this address has signed the
///         provider, the treasury, the gas reserve and the rate. There is no owner, no
///         setter and no path that sends a token anywhere but to those three addresses.
contract X402FeeVault {
    using SafeERC20 for IERC20;

    uint256 internal constant BPS = 10_000;
    address public immutable ROUTER;

    /// @notice Shares a sweep could not deliver, because the token refused the recipient.
    mapping(IERC20 token => uint256 amount) public providerOwed;
    mapping(IERC20 token => uint256 amount) public treasuryOwed;
    mapping(IERC20 token => uint256 amount) public reserveOwed;

    event PayoutDeferred(address indexed token, address indexed recipient, uint256 amount);

    modifier onlyRouter() {
        if (msg.sender != ROUTER) revert OnlyRouter();
        _;
    }

    constructor(address _router) {
        ROUTER = _router;
    }

    /// @notice Terms fixed in the address of this vault.
    function terms()
        public
        view
        returns (
            address provider,
            address treasury,
            address gasReserve,
            uint16 feeBps,
            uint256 gasAmount,
            bytes32 policyId
        )
    {
        return abi.decode(Clones.fetchCloneArgs(address(this)), (address, address, address, uint16, uint256, bytes32));
    }

    /// @notice Pays one settled payment out: fee to the treasury, network cost to the gas reserve, the rest to the provider.
    /// @dev Reverts if any transfer fails, so a payer is never charged for a
    ///      payment that cannot be delivered, and if a non-zero rate rounds to no fee.
    ///      Router only: a public partial payout would let anyone split a balance
    ///      into dust that rounds the fee to zero.
    function distribute(
        IERC20 _token,
        uint256 _amount
    ) external onlyRouter returns (uint256 providerAmount, uint256 feeAmount, uint256 gasAmount) {
        (address provider, address treasury, address gasReserve, uint16 feeBps, uint256 gas, ) = terms();
        (providerAmount, feeAmount, gasAmount) = split(_amount, feeBps, gas);
        if (feeBps > 0 && feeAmount == 0) revert FeeRoundsToZero();
        _token.safeTransfer(provider, providerAmount);
        if (feeAmount > 0) _token.safeTransfer(treasury, feeAmount);
        if (gasAmount > 0) _token.safeTransfer(gasReserve, gasAmount);
    }

    /// @notice Pays out everything the vault holds, each side on its own.
    /// @dev The money is already here, so a blocked side must not hold up the others:
    ///      its share is recorded and paid by a later sweep. Reverts if nothing moved.
    ///      The first three amounts split only what arrived since the last sweep.
    ///      `gasPaid` is what the gas reserve really received, with any share owed from before.
    function sweep(
        IERC20 _token
    ) external onlyRouter returns (uint256 providerAmount, uint256 feeAmount, uint256 gasAmount, uint256 gasPaid) {
        (address provider, address treasury, address gasReserve, uint16 feeBps, uint256 gas, ) = terms();
        uint256 balance = _token.balanceOf(address(this));
        // An issuer may destroy a balance. Capped, so that what is left can still be paid.
        uint256 toProvider = Math.min(providerOwed[_token], balance);
        uint256 toTreasury = Math.min(treasuryOwed[_token], balance - toProvider);
        uint256 toReserve = Math.min(reserveOwed[_token], balance - toProvider - toTreasury);

        (providerAmount, feeAmount, gasAmount) = split(balance - toProvider - toTreasury - toReserve, feeBps, gas);
        toProvider += providerAmount;
        toTreasury += feeAmount;
        toReserve += gasAmount;

        uint256 unpaidProvider = _tryPay(_token, provider, toProvider);
        uint256 unpaidTreasury = _tryPay(_token, treasury, toTreasury);
        uint256 unpaidReserve = _tryPay(_token, gasReserve, toReserve);
        if (unpaidProvider + unpaidTreasury + unpaidReserve == balance) revert NothingToSweep();
        providerOwed[_token] = unpaidProvider;
        treasuryOwed[_token] = unpaidTreasury;
        reserveOwed[_token] = unpaidReserve;
        gasPaid = toReserve - unpaidReserve;
    }

    /// @notice Price = gross minus network cost. The fee is taken out of the price
    ///         and rounded down, as in B2BSplitterV14.
    function split(
        uint256 _gross,
        uint256 _feeBps,
        uint256 _gas
    ) public pure returns (uint256 providerAmount, uint256 feeAmount, uint256 gasAmount) {
        gasAmount = _gross > _gas ? _gas : 0;
        uint256 price = _gross - gasAmount;
        feeAmount = (price * _feeBps) / BPS;
        providerAmount = price - feeAmount;
    }

    /// @return unpaid Zero, or the whole amount if the token refused the transfer.
    function _tryPay(IERC20 _token, address _to, uint256 _amount) private returns (uint256 unpaid) {
        if (_amount == 0 || _token.trySafeTransfer(_to, _amount)) return 0;
        emit PayoutDeferred(address(_token), _to, _amount);
        return _amount;
    }
}
