// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {AccessManaged} from 'aave-v4/dependencies/openzeppelin/AccessManaged.sol';
import {AuthorityUtils} from 'aave-v4/dependencies/openzeppelin/AuthorityUtils.sol';
import {AggregatorInterface} from '../../interfaces/AggregatorInterface.sol';
import {IIssuerModule} from '../../interfaces/IIssuerModule.sol';
import {IEquityMultiplierAdapter} from '../../interfaces/IEquityMultiplierAdapter.sol';

/**
 * @title EquityMultiplierAdapter
 * @author LlamaRisk
 * @notice Price adapter for a tokenized equity: Chainlink share-only price × A, the accepted
 * issuer multiplier. The issuer's multiplier m becomes A in three ways only:
 * - a dividend, inside a gate the adapter agent opened (A < m ≤ A × (1 + step));
 * - a split, through a scheduled hold and a permissionless release();
 * - a Council override.
 * @dev Access through the Aave v4 AccessManager. Agent role: openGate, closeGate, scheduleHold.
 * Council role: cancelHold, overrideRelease. The Council is the caller that can call cancelHold
 * immediately.
 */
// Windows are hours to days long, a few seconds of timestamp drift do not matter
// forge-lint: disable-start(block-timestamp)
contract EquityMultiplierAdapter is AccessManaged, IEquityMultiplierAdapter {
  uint256 internal constant WAD = 1e18;

  /// @inheritdoc IEquityMultiplierAdapter
  uint256 public constant MAX_STEP_CEILING = 0.01e18;

  /// @inheritdoc IEquityMultiplierAdapter
  uint256 public constant MIN_GATE_GAP = 20 days;

  /// @inheritdoc IEquityMultiplierAdapter
  uint256 public constant MAX_GATE_DURATION = 7 days;

  /// @inheritdoc IEquityMultiplierAdapter
  uint256 public constant MAX_HOLD_DURATION = 4 days;

  /// @inheritdoc IEquityMultiplierAdapter
  uint256 public constant MIN_HOLD_NOTICE = 24 hours;

  /// @inheritdoc IEquityMultiplierAdapter
  uint256 public constant RELEASE_BAND = 0.15e18;

  /// @inheritdoc IEquityMultiplierAdapter
  uint256 public constant RATIO_TOLERANCE = 1e14;

  /// @inheritdoc IEquityMultiplierAdapter
  uint256 public constant MAX_ROUND_WALK = 64;

  /// @inheritdoc IEquityMultiplierAdapter
  uint256 public immutable MAX_STEP;

  AggregatorInterface internal immutable _SHARE_FEED;
  IIssuerModule internal immutable _ISSUER_MODULE;
  address internal immutable _TOKEN;
  uint8 internal immutable _DECIMALS;

  /**
   * @dev Dividend gate, open iff expiresAt != 0. openedAt survives a close for the gap check
   */
  struct Gate {
    uint64 openedAt;
    uint64 expiresAt;
    uint128 step;
  }

  /**
   * @dev Hold record, exists iff at != 0. heldShare 0 means not cached yet
   */
  struct Hold {
    uint64 at;
    uint64 releaseAfter;
    uint128 k;
    int256 heldShare;
  }

  string internal _description;
  uint256 internal _accepted;
  Gate internal _gate;
  Hold internal _hold;
  bool internal _lastHoldReleased;

  /**
   * @param params parameters to create the adapter
   */
  constructor(EquityMultiplierAdapterParams memory params) AccessManaged(params.authority) {
    if (
      params.authority == address(0) ||
      params.shareFeed == address(0) ||
      params.issuerModule == address(0) ||
      params.token == address(0)
    ) revert ZeroAddress();
    if (params.maxStep > MAX_STEP_CEILING) revert InvalidMaxStep();

    _SHARE_FEED = AggregatorInterface(params.shareFeed);
    _ISSUER_MODULE = IIssuerModule(params.issuerModule);
    _TOKEN = params.token;
    MAX_STEP = params.maxStep;
    _DECIMALS = AggregatorInterface(params.shareFeed).decimals();
    _description = params.description;

    uint256 m = IIssuerModule(params.issuerModule).multiplier(params.token);
    if (m == 0) revert InvalidMultiplier();
    if (IIssuerModule(params.issuerModule).flagged(params.token)) revert IssuerFlagged();
    _share();

    _accepted = m;
    emit AcceptedUpdated(0, m);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function latestAnswer() external view returns (int256) {
    Hold memory h = _hold;
    if (_holding(h)) return _price(_heldShare(h), _accepted);
    return _price(_share(), _gated(false));
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function decimals() external view returns (uint8) {
    return _DECIMALS;
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function description() external view returns (string memory) {
    return _description;
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function accepted() external view returns (uint256) {
    return _gated(false);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function holdStatus() external view returns (bool holding, bool released) {
    return (_holding(_hold), _lastHoldReleased);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function issuerModule() external view returns (address) {
    return address(_ISSUER_MODULE);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function shareFeed() external view returns (address) {
    return address(_SHARE_FEED);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function token() external view returns (address) {
    return _TOKEN;
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function storedAccepted() external view returns (uint256) {
    return _accepted;
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function getGate() external view returns (uint256 step, uint64 openedAt, uint64 expiresAt) {
    Gate memory g = _gate;
    return (g.step, g.openedAt, g.expiresAt);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function getHold()
    external
    view
    returns (uint64 at, uint64 releaseAfter, uint256 k, int256 heldShare)
  {
    Hold memory h = _hold;
    return (h.at, h.releaseAfter, h.k, h.heldShare);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function openGate(uint256 step, uint64 expiresAt) external restricted {
    Gate memory g = _gate;
    if (g.expiresAt != 0) revert GateAlreadyOpen();
    if (step == 0 || step > MAX_STEP) revert InvalidStep();
    if (expiresAt <= block.timestamp || expiresAt > block.timestamp + MAX_GATE_DURATION) {
      revert InvalidExpiry();
    }
    if (
      g.openedAt != 0 &&
      block.timestamp < uint256(g.openedAt) + MIN_GATE_GAP &&
      !_isCouncil(_msgSender())
    ) revert GateTooSoon(uint256(g.openedAt) + MIN_GATE_GAP);

    // casting to 'uint128' is safe because step ≤ MAX_STEP ≤ MAX_STEP_CEILING
    // forge-lint: disable-next-line(unsafe-typecast)
    _gate = Gate({openedAt: uint64(block.timestamp), expiresAt: expiresAt, step: uint128(step)});
    emit GateOpened(step, expiresAt);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function closeGate() external {
    Gate memory g = _gate;
    if (g.expiresAt == 0) revert NoGate();
    if (block.timestamp < g.expiresAt) _checkCanCall(_msgSender(), _msgData());

    uint256 m = _gated(true);
    if (m != _accepted) _setAccepted(m);
    _closeGate();
    emit GateClosed(m);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function scheduleHold(uint64 at, uint64 releaseAfter, uint256 k) external restricted {
    if (_hold.at != 0) revert HoldAlreadyScheduled();
    if (
      k == 0 ||
      k > type(uint128).max ||
      releaseAfter < at ||
      uint256(releaseAfter) > uint256(at) + MAX_HOLD_DURATION ||
      at < block.timestamp ||
      (at < block.timestamp + MIN_HOLD_NOTICE && !_isCouncil(_msgSender()))
    ) revert InvalidHoldParams();

    // casting to 'uint128' is safe because k ≤ type(uint128).max is checked above
    // forge-lint: disable-next-line(unsafe-typecast)
    _hold = Hold({at: at, releaseAfter: releaseAfter, k: uint128(k), heldShare: 0});
    _lastHoldReleased = false;
    emit HoldScheduled(at, releaseAfter, k);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function hold() external {
    if (_hold.at != 0) revert HoldAlreadyScheduled();
    (bool ok, , bool flag) = _readIssuer();
    if (!ok || !flag) revert IssuerNotFlagged();

    int256 share = _share();
    uint64 nowTs = uint64(block.timestamp);
    // forge-lint: disable-next-line(unsafe-typecast)
    _hold = Hold({at: nowTs, releaseAfter: nowTs, k: uint128(WAD), heldShare: share});
    _lastHoldReleased = false;
    emit HoldStarted(nowTs, share);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function snapshotHold(uint80 roundIdHint) external {
    Hold memory h = _hold;
    if (h.at == 0) revert NoHold();
    if (block.timestamp < h.at) revert HoldNotStarted();
    if (h.heldShare != 0) revert AlreadySnapshotted();

    int256 share;
    uint80 roundId;
    if (roundIdHint == 0) {
      (share, roundId) = _shareAt(h.at);
    } else {
      share = _verifyHint(roundIdHint, h.at);
      roundId = roundIdHint;
    }

    _hold.heldShare = share;
    emit HoldSnapshotted(roundId, share);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function release() external {
    Hold memory h = _hold;
    if (h.at == 0) revert NoHold();
    if (block.timestamp < h.at) revert HoldNotStarted();
    if (block.timestamp < h.releaseAfter) revert ReleaseTooEarly();

    (bool ok, uint256 m, bool flag) = _readIssuer();
    if (!ok) revert IssuerUnreadable();
    if (flag) revert IssuerFlagged();

    uint256 a = _accepted;
    uint256 expected = (a * h.k) / WAD;
    if (_absDiff(m, expected) * WAD > expected * RATIO_TOLERANCE) {
      revert MultiplierMismatch(m, expected);
    }

    uint256 heldPrice = (uint256(_heldShare(h)) * a) / WAD;
    uint256 newPrice = (uint256(_share()) * m) / WAD;
    if (_absDiff(newPrice, heldPrice) * WAD > heldPrice * RELEASE_BAND) {
      revert PriceOutsideBand(newPrice, heldPrice);
    }

    _setAccepted(m);
    delete _hold;
    _lastHoldReleased = true;
    emit HoldReleased(m);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function cancelHold() external restricted {
    if (_hold.at == 0) revert NoHold();
    delete _hold;
    _lastHoldReleased = false;
    emit HoldCancelled();
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function overrideRelease() external restricted {
    (bool ok, uint256 m, ) = _readIssuer();
    if (!ok) revert IssuerUnreadable();

    _setAccepted(m);
    if (_hold.at != 0) {
      delete _hold;
      _lastHoldReleased = true;
    }
    _closeGate();
    emit ReleaseOverridden(m);
  }

  /**
   * @notice Reads the issuer without reverting
   * @return ok false if a module call reverted or m is 0
   * @return m the issuer's multiplier
   * @return flag the issuer's flag
   */
  function _readIssuer() internal view returns (bool ok, uint256 m, bool flag) {
    try _ISSUER_MODULE.multiplier(_TOKEN) returns (uint256 m_) {
      m = m_;
    } catch {
      return (false, 0, false);
    }
    try _ISSUER_MODULE.flagged(_TOKEN) returns (bool f) {
      flag = f;
    } catch {
      return (false, 0, false);
    }
    ok = m != 0;
  }

  /**
   * @notice Live share price, reverts if ≤ 0
   */
  function _share() internal view returns (int256 s) {
    s = _SHARE_FEED.latestAnswer();
    if (s <= 0) revert InvalidSharePrice();
  }

  /**
   * @notice Whether a hold is in force: started and not lapsed
   */
  function _holding(Hold memory h) internal view returns (bool) {
    return
      h.at != 0 && block.timestamp >= h.at && block.timestamp < uint256(h.at) + MAX_HOLD_DURATION;
  }

  /**
   * @notice Whether m is a rise over a within the step
   */
  function _withinStep(uint256 a, uint256 m, uint256 step) internal pure returns (bool) {
    return m > a && m <= a + (a * step) / WAD;
  }

  /**
   * @notice A, or m if it passes the open gate
   * @param ignoreExpiry treat an expired gate as open (closeGate)
   */
  function _gated(bool ignoreExpiry) internal view returns (uint256 a) {
    a = _accepted;
    Gate memory g = _gate;
    if (g.expiresAt == 0 || (!ignoreExpiry && block.timestamp >= g.expiresAt)) return a;
    if (_holding(_hold)) return a;
    (bool ok, uint256 m, bool flag) = _readIssuer();
    if (ok && !flag && _withinStep(a, m, g.step)) return m;
  }

  /**
   * @notice share × multiplier, reverts if 0
   */
  function _price(int256 share, uint256 mult) internal pure returns (int256) {
    // casting to 'uint256' is safe because callers pass share > 0
    // forge-lint: disable-next-line(unsafe-typecast)
    uint256 p = (uint256(share) * mult) / WAD;
    if (p == 0) revert InvalidSharePrice();
    // casting to 'int256' is safe because share * mult < 2^256 bounds p below 2^256 / WAD
    // forge-lint: disable-next-line(unsafe-typecast)
    return int256(p);
  }

  /**
   * @notice Share price of the newest round with updatedAt ≤ t, walking back from the latest
   * round at most MAX_ROUND_WALK rounds and never across a phase
   */
  function _shareAt(uint64 t) internal view returns (int256 answer, uint80 roundId) {
    uint256 updatedAt;
    (roundId, answer, , updatedAt, ) = _SHARE_FEED.latestRoundData();
    for (uint256 i; updatedAt > t; ++i) {
      // the low 64 bits of a proxy round id are the aggregator round id within the phase
      // forge-lint: disable-next-line(unsafe-typecast)
      if (i == MAX_ROUND_WALK || uint64(roundId) <= 1) revert HeldShareUnavailable();
      --roundId;
      try _SHARE_FEED.getRoundData(roundId) returns (
        uint80,
        int256 answer_,
        uint256,
        uint256 updatedAt_,
        uint80
      ) {
        (answer, updatedAt) = (answer_, updatedAt_);
      } catch {
        revert HeldShareUnavailable();
      }
      if (updatedAt == 0) revert HeldShareUnavailable();
    }
    if (answer <= 0) revert InvalidSharePrice();
  }

  /**
   * @notice Checks a round hint is the newest round of the current phase with updatedAt ≤ t
   * @return share the hinted round's answer
   */
  function _verifyHint(uint80 hint, uint64 t) internal view returns (int256 share) {
    (uint80 latestId, , , , ) = _SHARE_FEED.latestRoundData();
    if (hint > latestId || hint >> 64 != latestId >> 64) revert InvalidRoundHint();

    uint256 updatedAt;
    (share, updatedAt) = _roundData(hint);
    if (updatedAt == 0 || updatedAt > t || share <= 0) revert InvalidRoundHint();

    if (hint != latestId) {
      (, uint256 nextUpdatedAt) = _roundData(hint + 1);
      // a later round also at or before t means the hint is too old; a missing one means it is latest
      if (nextUpdatedAt != 0 && nextUpdatedAt <= t) revert InvalidRoundHint();
    }
  }

  /**
   * @notice Round answer and updatedAt, zeros if the round is missing or the read reverts
   */
  function _roundData(uint80 roundId) internal view returns (int256 answer, uint256 updatedAt) {
    try _SHARE_FEED.getRoundData(roundId) returns (
      uint80,
      int256 answer_,
      uint256,
      uint256 updatedAt_,
      uint80
    ) {
      return (answer_, updatedAt_);
    } catch {
      return (0, 0);
    }
  }

  /**
   * @notice Cached held share, or the walk-back value if not cached
   */
  function _heldShare(Hold memory h) internal view returns (int256 s) {
    if (h.heldShare != 0) return h.heldShare;
    (s, ) = _shareAt(h.at);
  }

  /**
   * @notice Whether the caller can call cancelHold immediately
   */
  function _isCouncil(address caller) internal view returns (bool immediate) {
    (immediate, ) = AuthorityUtils.canCallWithDelay(
      authority(),
      caller,
      address(this),
      IEquityMultiplierAdapter.cancelHold.selector
    );
  }

  function _setAccepted(uint256 m) internal {
    emit AcceptedUpdated(_accepted, m);
    _accepted = m;
  }

  function _closeGate() internal {
    _gate.expiresAt = 0;
    _gate.step = 0;
  }

  function _absDiff(uint256 x, uint256 y) internal pure returns (uint256) {
    return x > y ? x - y : y - x;
  }
}
// forge-lint: disable-end(block-timestamp)
