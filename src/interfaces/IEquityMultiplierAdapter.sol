// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

interface IEquityMultiplierAdapter {
  /**
   * @notice Parameters to create adapter
   * @param authority Aave v4 AccessManager
   * @param shareFeed Chainlink share-only price feed
   * @param issuerModule Reads the issuer's multiplier and flag
   * @param token Tokenized equity
   * @param maxStep Largest dividend step a gate can open, 18 decimals, 0 for non-payers
   * @param description Description of the adapter
   */
  struct EquityMultiplierAdapterParams {
    address authority;
    address shareFeed;
    address issuerModule;
    address token;
    uint256 maxStep;
    string description;
  }

  event AcceptedUpdated(uint256 oldAccepted, uint256 newAccepted);
  event GateOpened(uint256 step, uint256 expiresAt);
  event GateClosed(uint256 accepted);
  event HoldScheduled(uint256 at, uint256 releaseAfter, uint256 k);
  event HoldSnapshotted(uint256 heldShare);
  event HoldReleased(uint256 accepted);
  event HoldCancelled();

  error ZeroAddress();
  error InvalidMultiplier();
  error InvalidSharePrice();
  error InvalidGate();
  error InvalidHold();
  error IssuerFlagged();
  error HoldNotTriggered();
  error IssuerUnreadable();
  error GateAlreadyOpen();
  error GateTooSoon();
  error NoGate();
  error HoldAlreadyScheduled();
  error NoHold();
  error TooEarly();
  error AlreadySnapshotted();
  error HeldShareUnavailable();
  error MultiplierMismatch(uint256 m, uint256 expected);
  error PriceOutsideBand(uint256 newPrice, uint256 heldPrice);

  /// @notice Share price × A, or the held share price × A during a hold
  function latestAnswer() external view returns (int256);

  function decimals() external view returns (uint8);

  function description() external view returns (string memory);

  /// @notice A, or m if it passes the open gate
  function accepted() external view returns (uint256);

  /// @notice Whether a hold is in force, and whether the last one was released
  function holdStatus() external view returns (bool holding, bool released);

  function issuerModule() external view returns (address);

  /// @notice Opens a dividend gate: accepts A < m ≤ A × (1 + step) until closed. Not while a hold is scheduled
  function openGate(uint256 step, uint64 expiresAt) external;

  /// @notice Closes the gate and saves A = m if it passes. Anyone after expiry
  function closeGate() external;

  /// @notice Schedules a split hold from `at`, released from `releaseAfter` once m = A × k. Not while a gate is open
  function scheduleHold(uint64 at, uint64 releaseAfter, uint256 k) external;

  /// @notice Starts a hold now, or brings a scheduled one forward, while the issuer flag is on or
  /// m is outside [A, A × (1 + MAX_STEP)]
  function hold() external;

  /// @notice Caches the held share price, the last share round at or before the hold start. Anyone
  function snapshotHold() external;

  /// @notice Ends the hold and saves A = m once the release checks pass. Anyone
  function release() external;

  /// @notice Cancels the hold, A unchanged. Council
  function cancelHold() external;

  /// @notice Saves A = m, ends any hold and gate. Council
  function overrideRelease() external;
}
