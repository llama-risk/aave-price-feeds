// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.19;

import {IIssuerModule} from '../../../src/interfaces/IIssuerModule.sol';

contract IssuerModuleMock is IIssuerModule {
  uint256 internal _multiplier;
  bool internal _flagged;
  bool public reverts;

  constructor(uint256 multiplier_) {
    _multiplier = multiplier_;
  }

  function setMultiplier(uint256 multiplier_) external {
    _multiplier = multiplier_;
  }

  function setFlagged(bool flagged_) external {
    _flagged = flagged_;
  }

  function setReverts(bool reverts_) external {
    reverts = reverts_;
  }

  function multiplier(address) external view returns (uint256) {
    require(!reverts, 'MODULE_REVERTS');
    return _multiplier;
  }

  function flagged(address) external view returns (bool) {
    require(!reverts, 'MODULE_REVERTS');
    return _flagged;
  }

  function staged(address) external pure returns (uint256, uint64) {}
}
