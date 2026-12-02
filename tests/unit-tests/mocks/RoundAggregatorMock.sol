// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.19;

/// @dev Chainlink proxy with round history. Round id = (phase << 64) | n, n from 1
contract RoundAggregatorMock {
  struct Round {
    int256 answer;
    uint256 updatedAt;
  }

  uint8 public constant decimals = 8;
  uint16 public phase = 1;
  bool public reverts;
  mapping(uint16 => uint64) public roundCount;
  mapping(uint80 => Round) internal _rounds;

  function pushRound(int256 answer, uint256 updatedAt) public {
    _rounds[(uint80(phase) << 64) | ++roundCount[phase]] = Round(answer, updatedAt);
  }

  function setLatestAnswer(int256 answer) external {
    pushRound(answer, block.timestamp);
  }

  function setPhase(uint16 phase_) external {
    phase = phase_;
  }

  function setReverts(bool reverts_) external {
    reverts = reverts_;
  }

  function latestAnswer() external view returns (int256 answer) {
    (, answer, , , ) = latestRoundData();
  }

  function latestRoundData() public view returns (uint80, int256, uint256, uint256, uint80) {
    return getRoundData((uint80(phase) << 64) | roundCount[phase]);
  }

  function getRoundData(
    uint80 roundId
  ) public view returns (uint80, int256, uint256, uint256, uint80) {
    require(!reverts, 'FEED_REVERTS');
    Round memory r = _rounds[roundId];
    return (roundId, r.answer, r.updatedAt, r.updatedAt, roundId);
  }
}
