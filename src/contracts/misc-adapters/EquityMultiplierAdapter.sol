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
 * @notice Prices a tokenized equity as share price × A, the accepted issuer multiplier.
 * The issuer's multiplier m becomes A only inside a dividend gate, through a split hold's release,
 * or by a Council override.
 */
contract EquityMultiplierAdapter is AccessManaged, IEquityMultiplierAdapter {
  struct Gate {
    uint256 step;
    uint256 openedAt;
    uint256 expiresAt; // 0 when closed
  }

  struct Hold {
    uint256 at; // 0 when none
    uint256 releaseAfter;
    uint256 k;
    uint256 heldShare; // 0 until snapshotted
  }

  uint256 public constant MAX_STEP_CEILING = 0.01e18;
  uint256 public constant MIN_GATE_GAP = 20 days;
  uint256 public constant MAX_GATE_DURATION = 7 days;
  uint256 public constant MAX_HOLD_DURATION = 4 days;
  uint256 public constant MIN_HOLD_NOTICE = 24 hours;
  uint256 public constant RELEASE_BAND = 0.15e18;
  uint256 public constant RATIO_TOLERANCE = 1e14;
  uint256 internal constant WAD = 1e18;

  AggregatorInterface public immutable SHARE_FEED;
  IIssuerModule public immutable ISSUER_MODULE;
  address public immutable TOKEN;
  uint256 public immutable MAX_STEP;
  uint8 public immutable DECIMALS;

  uint256 public storedAccepted;
  Gate public gate;
  Hold public scheduledHold;
  bool internal _lastHoldReleased;
  string internal _description;

  constructor(EquityMultiplierAdapterParams memory params) AccessManaged(params.authority) {
    if (
      params.authority == address(0) ||
      params.shareFeed == address(0) ||
      params.issuerModule == address(0) ||
      params.token == address(0)
    ) revert ZeroAddress();
    if (params.maxStep > MAX_STEP_CEILING) revert InvalidGate();

    SHARE_FEED = AggregatorInterface(params.shareFeed);
    ISSUER_MODULE = IIssuerModule(params.issuerModule);
    TOKEN = params.token;
    MAX_STEP = params.maxStep;
    DECIMALS = SHARE_FEED.decimals();
    _description = params.description;

    uint256 m = ISSUER_MODULE.multiplier(TOKEN);
    if (m == 0) revert InvalidMultiplier();
    if (ISSUER_MODULE.flagged(TOKEN)) revert IssuerFlagged();
    _share();
    _setAccepted(m);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function latestAnswer() external view returns (int256) {
    Hold memory h = scheduledHold;
    uint256 price = _holding(h)
      ? (_heldShare(h) * storedAccepted) / WAD
      : (_share() * _gated(false)) / WAD;
    if (price == 0) revert InvalidSharePrice();
    // forge-lint: disable-next-line(unsafe-typecast)
    return int256(price);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function decimals() external view returns (uint8) {
    return DECIMALS;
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
    return (_holding(scheduledHold), _lastHoldReleased);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function issuerModule() external view returns (address) {
    return address(ISSUER_MODULE);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function openGate(uint256 step, uint64 expiresAt) external restricted {
    Gate memory g = gate;
    if (g.expiresAt != 0) revert GateAlreadyOpen();
    if (
      step == 0 ||
      step > MAX_STEP ||
      expiresAt <= block.timestamp ||
      expiresAt > block.timestamp + MAX_GATE_DURATION
    ) revert InvalidGate();
    if (g.openedAt != 0 && block.timestamp < g.openedAt + MIN_GATE_GAP && !_isCouncil(_msgSender()))
      revert GateTooSoon();

    gate = Gate(step, block.timestamp, expiresAt);
    emit GateOpened(step, expiresAt);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function closeGate() external {
    if (gate.expiresAt == 0) revert NoGate();
    if (block.timestamp < gate.expiresAt) _checkCanCall(_msgSender(), _msgData());

    uint256 m = _gated(true);
    if (m != storedAccepted) _setAccepted(m);
    _closeGate();
    emit GateClosed(m);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function scheduleHold(uint64 at, uint64 releaseAfter, uint256 k) external restricted {
    if (scheduledHold.at != 0) revert HoldAlreadyScheduled();
    if (
      k == 0 ||
      releaseAfter < at ||
      releaseAfter > at + MAX_HOLD_DURATION ||
      at < block.timestamp ||
      (at < block.timestamp + MIN_HOLD_NOTICE && !_isCouncil(_msgSender()))
    ) revert InvalidHold();

    _startHold(at, releaseAfter, k, 0);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function hold() external {
    Hold memory h = scheduledHold;
    if (_holding(h)) revert HoldAlreadyScheduled();
    (bool ok, uint256 m, bool flag) = _readIssuer();
    if (!ok || !(flag || _unexplained(m))) revert HoldNotTriggered();

    uint256 share = _share();
    if (h.at != 0) {
      // a scheduled hold starts now and keeps its k and release time
      _startHold(block.timestamp, h.releaseAfter, h.k, share);
    } else {
      _startHold(block.timestamp, block.timestamp, WAD, share);
    }
    emit HoldSnapshotted(share);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function snapshotHold() external {
    Hold memory h = scheduledHold;
    if (h.at == 0) revert NoHold();
    if (block.timestamp < h.at) revert TooEarly();
    if (h.heldShare != 0) revert AlreadySnapshotted();

    uint256 share = _shareAt(h.at);
    scheduledHold.heldShare = share;
    emit HoldSnapshotted(share);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function release() external {
    Hold memory h = scheduledHold;
    if (h.at == 0) revert NoHold();
    if (block.timestamp < h.releaseAfter) revert TooEarly();

    (bool ok, uint256 m, bool flag) = _readIssuer();
    if (!ok) revert IssuerUnreadable();
    if (flag) revert IssuerFlagged();

    uint256 a = storedAccepted;
    uint256 expected = (a * h.k) / WAD;
    if (_absDiff(m, expected) * WAD > expected * RATIO_TOLERANCE) {
      revert MultiplierMismatch(m, expected);
    }

    uint256 heldPrice = (_heldShare(h) * a) / WAD;
    uint256 newPrice = (_share() * m) / WAD;
    if (_absDiff(newPrice, heldPrice) * WAD > heldPrice * RELEASE_BAND) {
      revert PriceOutsideBand(newPrice, heldPrice);
    }

    _setAccepted(m);
    _endHold(true);
    emit HoldReleased(m);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function cancelHold() external restricted {
    if (scheduledHold.at == 0) revert NoHold();
    _endHold(false);
    emit HoldCancelled();
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function overrideRelease() external restricted {
    (bool ok, uint256 m, ) = _readIssuer();
    if (!ok) revert IssuerUnreadable();

    _setAccepted(m);
    if (scheduledHold.at != 0) _endHold(true);
    _closeGate();
  }

  /// @dev Never reverts: a failing module reads as not ok
  function _readIssuer() internal view returns (bool ok, uint256 m, bool flag) {
    try ISSUER_MODULE.multiplier(TOKEN) returns (uint256 m_) {
      m = m_;
    } catch {
      return (false, 0, false);
    }
    try ISSUER_MODULE.flagged(TOKEN) returns (bool flag_) {
      flag = flag_;
    } catch {
      return (false, 0, false);
    }
    ok = m != 0;
  }

  function _share() internal view returns (uint256) {
    int256 share = SHARE_FEED.latestAnswer();
    if (share <= 0) revert InvalidSharePrice();
    return uint256(share);
  }

  /// @dev Share price of the last round at or before t in the current phase: steps back from the latest round, then bisects
  function _shareAt(uint256 t) internal view returns (uint256) {
    (uint80 roundId, int256 answer, , uint256 updatedAt, ) = SHARE_FEED.latestRoundData();
    if (updatedAt > t) {
      uint256 phase = (uint256(roundId) >> 64) << 64;
      uint256 hi = uint64(roundId); // a round after t
      uint256 lo; // the last round found at or before t
      for (uint256 step = 1; lo == 0; step *= 2) {
        if (hi <= 1) revert HeldShareUnavailable();
        uint256 probe = hi > step + 1 ? hi - step : 1;
        (int256 a, uint256 u) = _round(phase | probe);
        if (u <= t) (lo, answer) = (probe, a);
        else hi = probe;
      }
      while (hi - lo > 1) {
        uint256 mid = (lo + hi) / 2;
        (int256 a, uint256 u) = _round(phase | mid);
        if (u <= t) (lo, answer) = (mid, a);
        else hi = mid;
      }
    }
    if (answer <= 0) revert InvalidSharePrice();
    return uint256(answer);
  }

  function _round(uint256 roundId) internal view returns (int256 answer, uint256 updatedAt) {
    // forge-lint: disable-next-line(unsafe-typecast)
    try SHARE_FEED.getRoundData(uint80(roundId)) returns (uint80, int256 a, uint256, uint256 u, uint80) {
      (answer, updatedAt) = (a, u);
    } catch {
      revert HeldShareUnavailable();
    }
    if (updatedAt == 0) revert HeldShareUnavailable();
  }

  function _heldShare(Hold memory h) internal view returns (uint256) {
    return h.heldShare != 0 ? h.heldShare : _shareAt(h.at);
  }

  /// @dev A hold is in force from its start until release, cancelHold or overrideRelease
  function _holding(Hold memory h) internal view returns (bool) {
    return h.at != 0 && block.timestamp >= h.at;
  }

  /// @dev m moved outside what a dividend explains: below A or above A × (1 + MAX_STEP)
  function _unexplained(uint256 m) internal view returns (bool) {
    uint256 a = storedAccepted;
    return m < a || m > a + (a * MAX_STEP) / WAD;
  }

  /// @dev A, or m if the gate admits it. closeGate ignores the expiry
  function _gated(bool ignoreExpiry) internal view returns (uint256) {
    uint256 a = storedAccepted;
    Gate memory g = gate;
    if (g.expiresAt == 0 || (!ignoreExpiry && block.timestamp >= g.expiresAt)) return a;
    if (_holding(scheduledHold)) return a;

    (bool ok, uint256 m, bool flag) = _readIssuer();
    return ok && !flag && m > a && m <= a + (a * g.step) / WAD ? m : a;
  }

  /// @dev The Council is whoever can call cancelHold without delay
  function _isCouncil(address caller) internal view returns (bool immediate) {
    (immediate, ) = AuthorityUtils.canCallWithDelay(
      authority(),
      caller,
      address(this),
      this.cancelHold.selector
    );
  }

  function _startHold(uint256 at, uint256 releaseAfter, uint256 k, uint256 heldShare) internal {
    scheduledHold = Hold(at, releaseAfter, k, heldShare);
    _lastHoldReleased = false;
    emit HoldScheduled(at, releaseAfter, k);
  }

  function _endHold(bool released) internal {
    delete scheduledHold;
    _lastHoldReleased = released;
  }

  function _closeGate() internal {
    gate.expiresAt = 0;
    gate.step = 0;
  }

  function _setAccepted(uint256 m) internal {
    emit AcceptedUpdated(storedAccepted, m);
    storedAccepted = m;
  }

  function _absDiff(uint256 x, uint256 y) internal pure returns (uint256) {
    return x > y ? x - y : y - x;
  }
}
