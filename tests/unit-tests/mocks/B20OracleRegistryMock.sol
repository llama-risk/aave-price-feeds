// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.19;

contract B20OracleRegistryMock {
  mapping(address => uint256) public multiplier;
  mapping(address => bool) public paused;

  function setOracleParams(address token, uint256 multiplier_, bool paused_) external {
    (multiplier[token], paused[token]) = (multiplier_, paused_);
  }

  function getOracleParams(address token) external view returns (uint256, bool) {
    return (multiplier[token], paused[token]);
  }
}
