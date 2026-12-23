// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {AccessManaged} from 'aave-v4/dependencies/openzeppelin/AccessManaged.sol';
import {AuthorityUtils} from 'aave-v4/dependencies/openzeppelin/AuthorityUtils.sol';
import {WadRayMath} from 'aave-v4/libraries/math/WadRayMath.sol';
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
  using WadRayMath for uint256;

  uint256 public constant MIN_GATE_GAP = 20 days;
  uint256 public constant MAX_GATE_DURATION = 7 days;
  uint256 public constant MAX_RELEASE_DELAY = 4 days;
  uint256 public constant MIN_HOLD_NOTICE = 24 hours;
  uint256 public constant MAX_HOLD_LEAD = 3 days;

  uint256 internal constant MAX_STEP_CEILING = 0.01e18;
  uint256 internal constant RELEASE_BAND = 0.15e18;
  // a stale share price is off by k, so the band can't tell k this close to 1 from a real move
  uint256 internal constant COUNCIL_SPLIT_BAND = 0.3e18;
  uint256 internal constant RATIO_TOLERANCE = 1e14;
  uint256 internal constant WAD = WadRayMath.WAD;

  AggregatorInterface public immutable SHARE_FEED;
  IIssuerModule public immutable ISSUER_MODULE;
  address public immutable TOKEN;
  uint256 public immutable MAX_STEP;
  uint8 public immutable DECIMALS;

  uint256 public storedAccepted;
  Gate public gate;
  Hold public scheduledHold;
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

    (uint256 m, bool flag) = ISSUER_MODULE.issuerState(TOKEN);
    if (m == 0) revert InvalidMultiplier();
    if (flag) revert IssuerFlagged();
    _share();
    _setAccepted(m);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function latestAnswer() external view returns (int256) {
    Hold memory h = scheduledHold;
    uint256 price = _holding(h)
      ? _heldShare(h).wadMulDown(storedAccepted)
      : _share().wadMulDown(_gated());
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
    return _gated();
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function holding() external view returns (bool) {
    return _holding(scheduledHold);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function issuerModule() external view returns (address) {
    return address(ISSUER_MODULE);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function checkOpenGate(uint256 step, uint64 expiresAt) public view {
    Gate memory g = gate;
    if (g.expiresAt != 0) revert GateAlreadyOpen();
    if (_holding(scheduledHold)) revert HoldInForce();
    if (
      step == 0 ||
      step > MAX_STEP ||
      expiresAt <= block.timestamp ||
      expiresAt > block.timestamp + MAX_GATE_DURATION
    ) revert InvalidGate();
    if (g.openedAt != 0 && block.timestamp < g.openedAt + MIN_GATE_GAP && !_isCouncil(_msgSender()))
      revert GateTooSoon();
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function openGate(uint256 step, uint64 expiresAt) external restricted {
    checkOpenGate(step, expiresAt);
    gate = Gate(step, block.timestamp, expiresAt);
    emit GateOpened(step, expiresAt);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function checkCloseGate() public view {
    if (gate.expiresAt == 0) revert NoGate();
    // the release takes the gate's step
    if (_holding(scheduledHold)) revert HoldInForce();
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function closeGate() external {
    checkCloseGate();
    if (block.timestamp < gate.expiresAt) _checkCanCall(_msgSender(), _msgData());

    uint256 m = _gated();
    if (m != storedAccepted) _setAccepted(m);
    _closeGate(m);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function checkScheduleHold(uint64 at, uint64 releaseAfter, uint256 k) public view {
    if (scheduledHold.at != 0) revert HoldAlreadyScheduled();
    if (
      k == 0 ||
      releaseAfter < at ||
      releaseAfter > at + MAX_RELEASE_DELAY ||
      at < block.timestamp ||
      at > block.timestamp + MAX_HOLD_LEAD ||
      (at < block.timestamp + MIN_HOLD_NOTICE && !_isCouncil(_msgSender()))
    ) revert InvalidHold();
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function scheduleHold(uint64 at, uint64 releaseAfter, uint256 k) external restricted {
    checkScheduleHold(at, releaseAfter, k);
    _startHold(at, releaseAfter, k, 0);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function checkHold() public view {
    if (_holding(scheduledHold)) revert HoldAlreadyScheduled();
    (bool ok, uint256 m, bool flag) = _readIssuer();
    if (!ok || !(flag || _unexplained(m))) revert HoldNotTriggered();
    _share();
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function hold() external restricted {
    checkHold();
    Hold memory h = scheduledHold;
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
  function checkSnapshotHold() public view returns (uint256 share) {
    Hold memory h = scheduledHold;
    if (h.at == 0) revert NoHold();
    if (block.timestamp < h.at) revert TooEarly();
    if (h.heldShare != 0) revert AlreadySnapshotted();
    return _shareAt(h.at);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function snapshotHold() external {
    uint256 share = checkSnapshotHold();
    scheduledHold.heldShare = share;
    emit HoldSnapshotted(share);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function checkRelease() public view returns (uint256 m) {
    Hold memory h = scheduledHold;
    if (h.at == 0) revert NoHold();
    if (block.timestamp < h.releaseAfter) revert TooEarly();
    if (h.k != WAD && _absDiff(h.k, WAD) < COUNCIL_SPLIT_BAND) revert SplitNeedsCouncil();

    bool ok;
    bool flag;
    (ok, m, flag) = _readIssuer();
    if (!ok) revert IssuerUnreadable();
    if (flag) revert IssuerFlagged();

    uint256 a = storedAccepted;
    uint256 expected = a.wadMulDown(h.k);
    // m may include the open gate's dividend step
    uint256 step = gate.expiresAt != 0 ? gate.step : 0;
    if (m * WAD < expected * (WAD - RATIO_TOLERANCE) || m > expected + expected.wadMulDown(step)) {
      revert MultiplierMismatch(m, expected);
    }

    uint256 heldPrice = _heldShare(h).wadMulDown(a);
    uint256 newPrice = _share().wadMulDown(m);
    if (_absDiff(newPrice, heldPrice) * WAD > heldPrice * RELEASE_BAND) {
      revert PriceOutsideBand(newPrice, heldPrice);
    }
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function release() external {
    uint256 m = checkRelease();
    _setAccepted(m);
    _endHold();
    _closeGate(m);
    emit HoldReleased(m);
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function cancelHold() external restricted {
    if (scheduledHold.at == 0) revert NoHold();
    _endHold();
    emit HoldCancelled();
  }

  /// @inheritdoc IEquityMultiplierAdapter
  function overrideRelease() external restricted {
    (bool ok, uint256 m, ) = _readIssuer();
    if (!ok) revert IssuerUnreadable();

    _setAccepted(m);
    if (scheduledHold.at != 0) _endHold();
    _closeGate(m);
  }

  /// @dev Never reverts: a failing module reads as not ok
  function _readIssuer() internal view returns (bool ok, uint256 m, bool flag) {
    try ISSUER_MODULE.issuerState(TOKEN) returns (uint256 m_, bool flag_) {
      (ok, m, flag) = (m_ != 0, m_, flag_);
    } catch {}
  }

  function _share() internal view returns (uint256) {
    int256 share = SHARE_FEED.latestAnswer();
    if (share <= 0) revert InvalidSharePrice();
    return uint256(share);
  }

  /// @dev Share price of the last round at or before t in the current phase
  function _shareAt(uint256 t) internal view returns (uint256) {
    (uint80 roundId, int256 answer, , uint256 updatedAt, ) = SHARE_FEED.latestRoundData();
    if (updatedAt > t) {
      uint256 phase = (uint256(roundId) >> 64) << 64;
      uint256 hi = uint64(roundId);
      uint256 lo;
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
    try SHARE_FEED.getRoundData(uint80(roundId)) returns (
      uint80,
      int256 a,
      uint256,
      uint256 u,
      uint80
    ) {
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
    return m < a || m > a + a.wadMulDown(MAX_STEP);
  }

  /// @dev A, or m if an open gate admits it, expired or not
  function _gated() internal view returns (uint256) {
    uint256 a = storedAccepted;
    Gate memory g = gate;
    if (g.expiresAt == 0) return a;
    if (_holding(scheduledHold)) return a;

    (bool ok, uint256 m, bool flag) = _readIssuer();
    return ok && !flag && m > a && m <= a + a.wadMulDown(g.step) ? m : a;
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
    emit HoldScheduled(at, releaseAfter, k);
  }

  function _endHold() internal {
    delete scheduledHold;
  }

  /// @dev No-op without an open gate
  function _closeGate(uint256 accepted_) internal {
    if (gate.expiresAt == 0) return;
    gate.expiresAt = 0;
    gate.step = 0;
    emit GateClosed(accepted_);
  }

  function _setAccepted(uint256 m) internal {
    emit AcceptedUpdated(storedAccepted, m);
    storedAccepted = m;
  }

  function _absDiff(uint256 x, uint256 y) internal pure returns (uint256) {
    return x > y ? x - y : y - x;
  }
}
