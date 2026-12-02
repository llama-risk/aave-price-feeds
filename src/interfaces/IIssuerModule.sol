// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

/// @notice Reads a tokenized equity issuer's multiplier and corporate-action flag
interface IIssuerModule {
  /// @notice Multiplier in effect now, 18 decimals
  function multiplier(address token) external view returns (uint256 m);

  /// @notice Multiplier the issuer has scheduled and when it applies, (0, 0) if none
  function staged(address token) external view returns (uint256 m, uint64 at);

  /// @notice Whether the issuer has flagged the token for a corporate action
  function flagged(address token) external view returns (bool);
}
