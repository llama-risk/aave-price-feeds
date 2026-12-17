// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.19;

contract B20AssetMock {
  uint256 public newUIMultiplier;
  uint256 public effectiveAt;

  function setStaged(uint256 newUIMultiplier_, uint256 effectiveAt_) external {
    (newUIMultiplier, effectiveAt) = (newUIMultiplier_, effectiveAt_);
  }
}
