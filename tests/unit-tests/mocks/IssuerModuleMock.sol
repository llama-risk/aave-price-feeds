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

  function issuerState(address) external view returns (uint256, bool) {
    require(!reverts, 'MODULE_REVERTS');
    return (_multiplier, _flagged);
  }

  function staged(address) external pure returns (uint256, uint64) {}
}
