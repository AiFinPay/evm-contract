// SPDX-License-Identifier: MIT
pragma solidity 0.8.35;

/// @title IERC3009
/// @notice The parts of EIP-3009 used to settle x402 `exact` payments.
interface IERC3009 {
    /// @notice True once the authorization was used or cancelled.
    function authorizationState(address _authorizer, bytes32 _nonce) external view returns (bool);

    function transferWithAuthorization(
        address _from,
        address _to,
        uint256 _value,
        uint256 _validAfter,
        uint256 _validBefore,
        bytes32 _nonce,
        uint8 _v,
        bytes32 _r,
        bytes32 _s
    ) external;

    /// @dev Overload for smart-account (ERC-1271) signatures.
    function transferWithAuthorization(
        address _from,
        address _to,
        uint256 _value,
        uint256 _validAfter,
        uint256 _validBefore,
        bytes32 _nonce,
        bytes memory _signature
    ) external;
}
