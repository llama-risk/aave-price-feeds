// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.19;

/// @dev Minimal IAuthority: every allowed call is immediate
contract AccessManagerMock {
  mapping(address => mapping(bytes4 => bool)) public allowed;

  function setAllowed(address caller, bytes4 selector, bool allowed_) external {
    allowed[caller][selector] = allowed_;
  }

  function canCall(address caller, address, bytes4 selector) external view returns (bool, uint32) {
    return (allowed[caller][selector], 0);
  }
}
