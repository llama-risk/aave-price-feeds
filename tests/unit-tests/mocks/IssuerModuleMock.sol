// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.19;

import {IIssuerModule} from '../../../src/interfaces/IIssuerModule.sol';

contract IssuerModuleMock is IIssuerModule {
  uint256 internal _multiplier;
  bool internal _flagged;
  uint256 internal _stagedM;
  uint64 internal _stagedAt;
  bool public multiplierReverts;
  bool public flaggedReverts;
  address public lastToken;

  constructor(uint256 multiplier_) {
    _multiplier = multiplier_;
  }

  function setMultiplier(uint256 multiplier_) external {
    _multiplier = multiplier_;
  }

  function setFlagged(bool flagged_) external {
    _flagged = flagged_;
  }

  function setStaged(uint256 m, uint64 at) external {
    (_stagedM, _stagedAt) = (m, at);
  }

  function setMultiplierReverts(bool reverts_) external {
    multiplierReverts = reverts_;
  }

  function setFlaggedReverts(bool reverts_) external {
    flaggedReverts = reverts_;
  }

  function multiplier(address) external view returns (uint256) {
    require(!multiplierReverts, 'MULTIPLIER_REVERTS');
    return _multiplier;
  }

  function staged(address) external view returns (uint256, uint64) {
    return (_stagedM, _stagedAt);
  }

  function flagged(address) external view returns (bool) {
    require(!flaggedReverts, 'FLAGGED_REVERTS');
    return _flagged;
  }
}
