// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

/**
 * @title IEquityMultiplierAdapter
 * @author LlamaRisk
 * @notice Prices a tokenized equity as the share-only price times A, the accepted issuer multiplier.
 * The issuer's multiplier m becomes A through a dividend gate, a split hold and release, or a
 * Council override only.
 */
interface IEquityMultiplierAdapter {
  /**
   * @notice Parameters to create the adapter
   * @param authority Aave v4 AccessManager
   * @param shareFeed Chainlink share-only price feed
   * @param issuerModule issuer module reading m, staged m and the flag
   * @param token the tokenized equity
   * @param maxStep largest dividend step a gate can allow, WAD, at most MAX_STEP_CEILING, 0 for non-payers
   * @param description description of the feed
   */
  struct EquityMultiplierAdapterParams {
    address authority;
    address shareFeed;
    address issuerModule;
    address token;
    uint256 maxStep;
    string description;
  }

  /**
   * @dev Emitted when the accepted multiplier A changes
   * @param oldAccepted the previous A
   * @param newAccepted the new A
   */
  event AcceptedUpdated(uint256 oldAccepted, uint256 newAccepted);

  /**
   * @dev Emitted when a dividend gate opens
   * @param step largest accepted rise of m over A, WAD
   * @param expiresAt timestamp the gate stops accepting m
   */
  event GateOpened(uint256 step, uint64 expiresAt);

  /**
   * @dev Emitted when a dividend gate closes
   * @param accepted A after closing
   */
  event GateClosed(uint256 accepted);

  /**
   * @dev Emitted when a split hold is scheduled
   * @param at timestamp the hold starts
   * @param releaseAfter timestamp from which release() is allowed
   * @param k expected ratio of the new m to A, WAD
   */
  event HoldScheduled(uint64 at, uint64 releaseAfter, uint256 k);

  /**
   * @dev Emitted when anyone starts an immediate hold while the issuer flag is on
   * @param at timestamp the hold started
   * @param heldShare share price held
   */
  event HoldStarted(uint64 at, int256 heldShare);

  /**
   * @dev Emitted when the held share price of a scheduled hold is cached
   * @param roundId share feed round the held share price comes from
   * @param heldShare share price held
   */
  event HoldSnapshotted(uint80 roundId, int256 heldShare);

  /**
   * @dev Emitted when a hold is released
   * @param accepted the new A
   */
  event HoldReleased(uint256 accepted);

  /**
   * @dev Emitted when the Council cancels a hold
   */
  event HoldCancelled();

  /**
   * @dev Emitted when the Council sets A to the issuer's multiplier
   * @param accepted the new A
   */
  event ReleaseOverridden(uint256 accepted);

  error ZeroAddress();
  error InvalidMaxStep();
  error InvalidMultiplier();
  error InvalidSharePrice();
  error IssuerFlagged();
  error IssuerNotFlagged();
  error IssuerUnreadable();
  error InvalidStep();
  error InvalidExpiry();
  error GateAlreadyOpen();
  error GateTooSoon(uint256 nextAllowedAt);
  error NoGate();
  error InvalidHoldParams();
  error HoldAlreadyScheduled();
  error NoHold();
  error HoldNotStarted();
  error ReleaseTooEarly();
  error MultiplierMismatch(uint256 m, uint256 expected);
  error PriceOutsideBand(uint256 newPrice, uint256 heldPrice);
  error AlreadySnapshotted();
  error InvalidRoundHint();
  error HeldShareUnavailable();

  /**
   * @notice Price of the tokenized equity: held share × A while holding, else share × accepted()
   * @dev Reverts if the share feed reverts or returns ≤ 0
   * @return int256 price, in the share feed's decimals
   */
  function latestAnswer() external view returns (int256);

  /**
   * @notice Returns the feed decimals, those of the share feed
   * @return uint8 decimals
   */
  function decimals() external view returns (uint8);

  /**
   * @notice Returns the description of the feed
   * @return string description
   */
  function description() external view returns (string memory);

  /**
   * @notice Multiplier used for the price: m if it passes an open gate, else the stored A
   * @return uint256 multiplier, 18 decimals
   */
  function accepted() external view returns (uint256);

  /**
   * @notice Hold status
   * @return holding true from the hold start until release, cancel, override or the 4-day lapse
   * @return released true if the last hold ended through release() or overrideRelease()
   */
  function holdStatus() external view returns (bool holding, bool released);

  /**
   * @notice Issuer module, fixed at deploy
   */
  function issuerModule() external view returns (address);

  /**
   * @notice Chainlink share-only price feed
   */
  function shareFeed() external view returns (address);

  /**
   * @notice The tokenized equity
   */
  function token() external view returns (address);

  /**
   * @notice Stored accepted multiplier A, ignoring any open gate
   */
  function storedAccepted() external view returns (uint256);

  /**
   * @notice Current gate
   * @return step largest accepted rise, WAD, 0 if no gate is open
   * @return openedAt timestamp the last gate opened, kept after it closes
   * @return expiresAt expiry of the open gate, 0 if no gate is open
   */
  function getGate() external view returns (uint256 step, uint64 openedAt, uint64 expiresAt);

  /**
   * @notice Current hold record, all zero if none
   * @return at timestamp the hold starts
   * @return releaseAfter timestamp from which release() is allowed
   * @return k expected ratio of the new m to A, WAD
   * @return heldShare cached held share price, 0 if not cached yet
   */
  function getHold()
    external
    view
    returns (uint64 at, uint64 releaseAfter, uint256 k, int256 heldShare);

  /**
   * @notice Largest dividend step a gate can allow for this asset, WAD
   */
  function MAX_STEP() external view returns (uint256);

  /**
   * @notice Ceiling on MAX_STEP, 1%
   */
  function MAX_STEP_CEILING() external view returns (uint256);

  /**
   * @notice Minimum time between two gate openings, Council exempt
   */
  function MIN_GATE_GAP() external view returns (uint256);

  /**
   * @notice Longest a gate can stay open
   */
  function MAX_GATE_DURATION() external view returns (uint256);

  /**
   * @notice Longest a hold lasts, and the latest release time after its start
   */
  function MAX_HOLD_DURATION() external view returns (uint256);

  /**
   * @notice Minimum notice for a hold scheduled by the adapter agent
   */
  function MIN_HOLD_NOTICE() external view returns (uint256);

  /**
   * @notice Largest move of the new price from the held price on release, WAD
   */
  function RELEASE_BAND() external view returns (uint256);

  /**
   * @notice Largest relative gap between m and A × k on release, WAD
   */
  function RATIO_TOLERANCE() external view returns (uint256);

  /**
   * @notice Most share feed rounds walked back to find the held share price
   */
  function MAX_ROUND_WALK() external view returns (uint256);

  /**
   * @notice Opens a dividend gate: m is accepted while A < m ≤ A × (1 + step)
   * @dev Adapter agent and Council. One gate at a time, 20 days after the last one unless Council
   * @param step largest accepted rise, WAD, 0 < step ≤ MAX_STEP
   * @param expiresAt gate expiry, within MAX_GATE_DURATION from now
   */
  function openGate(uint256 step, uint64 expiresAt) external;

  /**
   * @notice Closes the gate, saving A = m if m passes it (expiry ignored)
   * @dev Adapter agent and Council before expiry, anyone at or after
   */
  function closeGate() external;

  /**
   * @notice Schedules a split hold: from `at` the price is held share × A until release
   * @dev Adapter agent (at least MIN_HOLD_NOTICE ahead) and Council (any time from now)
   * @param at timestamp the hold starts
   * @param releaseAfter timestamp from which release() is allowed, at ≤ releaseAfter ≤ at + 4 days
   * @param k expected ratio of the new m to A, WAD
   */
  function scheduleHold(uint64 at, uint64 releaseAfter, uint256 k) external;

  /**
   * @notice Starts a hold now with k = 1, holding the current share price
   * @dev Anyone, while the issuer flag is on and no hold record exists
   */
  function hold() external;

  /**
   * @notice Ends the hold and saves A = m
   * @dev Anyone, once the release time passed, the issuer flag is off, m = A × k within
   * RATIO_TOLERANCE and the new price is within RELEASE_BAND of the held price
   */
  function release() external;

  /**
   * @notice Deletes the hold record, A unchanged
   * @dev Council
   */
  function cancelHold() external;

  /**
   * @notice Sets A = m, ends any hold and closes any gate
   * @dev Council. Ignores the issuer flag, reverts if the issuer is unreadable
   */
  function overrideRelease() external;

  /**
   * @notice Caches the held share price of a started hold
   * @dev Anyone. Hint 0 walks back from the latest round, a non-zero hint is verified as the
   * newest round with updatedAt ≤ at in the current phase
   * @param roundIdHint share feed round id, 0 to walk
   */
  function snapshotHold(uint80 roundIdHint) external;
}
