// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

/**
 * @title IIssuerModule
 * @author LlamaRisk
 * @notice Reads a tokenized equity issuer's multiplier, staged multiplier and corporate-action flag.
 * One stateless module per issuer, the token is passed on every call.
 */
interface IIssuerModule {
  /**
   * @notice Issuer multiplier in effect now
   * @param token the tokenized equity
   * @return m the multiplier, 18 decimals
   */
  function multiplier(address token) external view returns (uint256 m);

  /**
   * @notice Multiplier the issuer has scheduled and when it applies
   * @param token the tokenized equity
   * @return m the staged multiplier, 18 decimals, 0 if none or not exposed
   * @return at the timestamp it applies from, 0 if none or not exposed
   */
  function staged(address token) external view returns (uint256 m, uint64 at);

  /**
   * @notice Issuer's corporate-action flag
   * @param token the tokenized equity
   * @return true while the issuer has flagged the token
   */
  function flagged(address token) external view returns (bool);
}
