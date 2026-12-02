// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.19;

import {IB20Asset} from '../../../src/interfaces/IB20Asset.sol';

contract B20AssetMock is IB20Asset {
  uint256 public multiplier;
  uint256 internal _newUIMultiplier;
  uint256 internal _effectiveAt;
  bool public newUIMultiplierReverts;
  bool public effectiveAtReverts;

  function setMultiplier(uint256 multiplier_) external {
    multiplier = multiplier_;
  }

  function setStaged(uint256 newUIMultiplier_, uint256 effectiveAt_) external {
    (_newUIMultiplier, _effectiveAt) = (newUIMultiplier_, effectiveAt_);
  }

  function setReverts(bool newUIMultiplierReverts_, bool effectiveAtReverts_) external {
    (newUIMultiplierReverts, effectiveAtReverts) = (newUIMultiplierReverts_, effectiveAtReverts_);
  }

  function newUIMultiplier() external view returns (uint256) {
    require(!newUIMultiplierReverts, 'NEW_UI_MULTIPLIER_REVERTS');
    return _newUIMultiplier;
  }

  function effectiveAt() external view returns (uint256) {
    require(!effectiveAtReverts, 'EFFECTIVE_AT_REVERTS');
    return _effectiveAt;
  }
}
