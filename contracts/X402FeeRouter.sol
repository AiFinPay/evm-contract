// SPDX-License-Identifier: MIT
pragma solidity 0.8.35;

import { Clones } from "@openzeppelin/contracts/proxy/Clones.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { ReentrancyGuardTransient } from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import { IERC3009 } from "./interfaces/IERC3009.sol";
import { X402FeeVault } from "./X402FeeVault.sol";
import { InvalidTerms, UnexpectedAmount } from "./errors/Errors.sol";

/// @title X402FeeRouter
/// @notice Settles an unmodified x402 `exact` EIP-3009 payment and splits it in
///         the same transaction. The payer refunds the network cost with a fixed
///         `gasAmount` of the token. Permissionless and ownerless: the caller
///         cannot choose recipients, rate, refund or amount, because the
///         payer's signature names the vault and the vault address is the hash of
///         the terms.
/// @dev Anyone holding the authorization may submit it to the token directly.
///      The funds then wait in the vault, and `sweep` pays them out under the
///      same terms. A `settle` that comes too late does that sweep itself, so the
///      facilitator's transaction is not wasted. The split is therefore atomic through `settle` and
///      eventual otherwise; it is never redirectable.
contract X402FeeRouter is ReentrancyGuardTransient {
    struct Terms {
        address provider;
        address treasury;
        address gasReserve;
        uint16 feeBps;
        uint256 gasAmount;
        bytes32 policyId;
    }

    struct Authorization {
        address from;
        uint256 value;
        uint256 validAfter;
        uint256 validBefore;
        bytes32 nonce;
    }

    uint16 public constant MAX_FEE_BPS = 500;
    address public immutable VAULT_IMPLEMENTATION;

    event Settled(
        address indexed vault,
        address indexed payer,
        bytes32 indexed nonce,
        address token,
        uint256 providerAmount,
        uint256 feeAmount,
        uint256 gasAmount,
        bytes32 policyId
    );
    event Swept(
        address indexed vault,
        address indexed token,
        uint256 providerAmount,
        uint256 feeAmount,
        uint256 gasAmount
    );
    /// @notice `amount` of `token` reached the gas reserve. Together these add up to what it received.
    event GasCollected(address indexed gasReserve, address indexed token, address indexed vault, uint256 amount);

    constructor() {
        VAULT_IMPLEMENTATION = address(new X402FeeVault(address(this)));
    }

    /// @notice Address to advertise as x402 `payTo` for these terms.
    function vaultOf(Terms calldata _terms) public view returns (address) {
        return
            Clones.predictDeterministicAddressWithImmutableArgs(
                VAULT_IMPLEMENTATION,
                _encode(_terms),
                bytes32(0),
                address(this)
            );
    }

    /// @notice Executes the payer's authorization into the vault and pays it out.
    /// @dev If the authorization was already used, sweeps the vault instead and emits
    ///      `Swept`, never `Settled`: only `Settled` proves this very payment.
    function settle(
        Terms calldata _terms,
        address _token,
        Authorization calldata _auth,
        bytes calldata _signature
    ) external nonReentrant returns (uint256 providerAmount, uint256 feeAmount, uint256 gasAmount) {
        address vault = _ensureVault(_terms);
        if (IERC3009(_token).authorizationState(_auth.from, _auth.nonce)) return _sweep(_terms, vault, _token);

        uint256 balanceBefore = IERC20(_token).balanceOf(vault);
        _pull(_token, vault, _auth, _signature);
        uint256 received = IERC20(_token).balanceOf(vault) - balanceBefore;
        if (received != _auth.value || received <= _terms.gasAmount) revert UnexpectedAmount(_auth.value, received);

        (providerAmount, feeAmount, gasAmount) = X402FeeVault(vault).distribute(IERC20(_token), received);
        emit Settled(vault, _auth.from, _auth.nonce, _token, providerAmount, feeAmount, gasAmount, _terms.policyId);
        if (gasAmount > 0) emit GasCollected(_terms.gasReserve, _token, vault, gasAmount);
    }

    /// @notice Pays out a whole vault balance left by a directly submitted transfer.
    /// @dev Several transfers swept together refund the network cost once, in the
    ///      provider's favour. A balance too small for it carries none, so that no
    ///      money can get stuck. If the token refuses one recipient, the others are
    ///      still paid and the refused share waits in the vault for a later sweep.
    function sweep(
        Terms calldata _terms,
        address _token
    ) external nonReentrant returns (uint256 providerAmount, uint256 feeAmount, uint256 gasAmount) {
        return _sweep(_terms, _ensureVault(_terms), _token);
    }

    function _sweep(
        Terms calldata _terms,
        address _vault,
        address _token
    ) private returns (uint256 providerAmount, uint256 feeAmount, uint256 gasAmount) {
        uint256 gasPaid;
        (providerAmount, feeAmount, gasAmount, gasPaid) = X402FeeVault(_vault).sweep(IERC20(_token));
        emit Swept(_vault, _token, providerAmount, feeAmount, gasAmount);
        if (gasPaid > 0) emit GasCollected(_terms.gasReserve, _token, _vault, gasPaid);
    }

    function _pull(address _token, address _vault, Authorization calldata _auth, bytes calldata _signature) private {
        if (_signature.length == 65) {
            IERC3009(_token).transferWithAuthorization(
                _auth.from,
                _vault,
                _auth.value,
                _auth.validAfter,
                _auth.validBefore,
                _auth.nonce,
                uint8(_signature[64]),
                bytes32(_signature[0:32]),
                bytes32(_signature[32:64])
            );
        } else {
            // Smart-account (ERC-1271) signatures need the token's `bytes` overload.
            IERC3009(_token).transferWithAuthorization(
                _auth.from,
                _vault,
                _auth.value,
                _auth.validAfter,
                _auth.validBefore,
                _auth.nonce,
                _signature
            );
        }
    }

    function _ensureVault(Terms calldata _terms) private returns (address vault) {
        if (_terms.provider == address(0) || _terms.feeBps > MAX_FEE_BPS) revert InvalidTerms();
        if (_terms.treasury == address(0) || _terms.provider == _terms.treasury) revert InvalidTerms();
        if (_terms.gasReserve == address(0) || _terms.gasReserve == _terms.provider) revert InvalidTerms();
        if (_terms.gasReserve == _terms.treasury) revert InvalidTerms();
        vault = vaultOf(_terms);
        if (vault.code.length == 0) {
            Clones.cloneDeterministicWithImmutableArgs(VAULT_IMPLEMENTATION, _encode(_terms), bytes32(0));
        }
    }

    function _encode(Terms calldata _terms) private pure returns (bytes memory) {
        return
            abi.encode(
                _terms.provider,
                _terms.treasury,
                _terms.gasReserve,
                _terms.feeBps,
                _terms.gasAmount,
                _terms.policyId
            );
    }
}
