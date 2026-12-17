// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

/// @notice Reads a tokenized equity issuer's multiplier and corporate-action flag
interface IIssuerModule {
  /**
   * @notice Multiplier in effect now and the issuer's corporate-action flag, read together
   * @return m Multiplier, 18 decimals
   * @return flagged Whether the issuer has flagged the token for a corporate action
   */
  function issuerState(address token) external view returns (uint256 m, bool flagged);

  /// @notice Multiplier the issuer has scheduled and when it applies, (0, 0) if none
  function staged(address token) external view returns (uint256 m, uint64 at);
}
