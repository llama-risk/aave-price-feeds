// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.19;

/**
 * @dev Chainlink proxy with round history. Round id = (phase << 64) | n, n from 1.
 * A missing round returns zeros, or reverts if `missingRoundReverts` is set.
 */
contract RoundAggregatorMock {
  struct Round {
    int256 answer;
    uint256 updatedAt;
  }

  uint16 public phase = 1;
  uint8 public decimals = 8;
  string public description = 'SHARE / USD';
  bool public reverts;
  bool public missingRoundReverts;

  mapping(uint16 => uint64) public roundCount;
  mapping(uint80 => Round) internal _rounds;

  function pushRound(int256 answer, uint256 updatedAt) public returns (uint80 roundId) {
    roundId = (uint80(phase) << 64) | ++roundCount[phase];
    _rounds[roundId] = Round(answer, updatedAt);
  }

  /// @dev Pushes a round updated now
  function setLatestAnswer(int256 answer) external returns (uint80) {
    return pushRound(answer, block.timestamp);
  }

  function setPhase(uint16 phase_) external {
    phase = phase_;
  }

  function setReverts(bool reverts_) external {
    reverts = reverts_;
  }

  function setMissingRoundReverts(bool reverts_) external {
    missingRoundReverts = reverts_;
  }

  function setDecimals(uint8 decimals_) external {
    decimals = decimals_;
  }

  function latestId() public view returns (uint80) {
    return (uint80(phase) << 64) | roundCount[phase];
  }

  function latestAnswer() external view returns (int256) {
    require(!reverts, 'FEED_REVERTS');
    return _rounds[latestId()].answer;
  }

  function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
    require(!reverts, 'FEED_REVERTS');
    uint80 id = latestId();
    Round memory r = _rounds[id];
    return (id, r.answer, r.updatedAt, r.updatedAt, id);
  }

  function getRoundData(
    uint80 roundId
  ) external view returns (uint80, int256, uint256, uint256, uint80) {
    require(!reverts, 'FEED_REVERTS');
    Round memory r = _rounds[roundId];
    if (r.updatedAt == 0) {
      require(!missingRoundReverts, 'No data present');
      return (0, 0, 0, 0, 0);
    }
    return (roundId, r.answer, r.updatedAt, r.updatedAt, roundId);
  }
}
