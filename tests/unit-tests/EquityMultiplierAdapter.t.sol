// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import {Test} from 'forge-std/Test.sol';
import {IAccessManaged} from 'aave-v4/dependencies/openzeppelin/IAccessManaged.sol';

import {EquityMultiplierAdapter} from '../../src/contracts/misc-adapters/EquityMultiplierAdapter.sol';
import {IEquityMultiplierAdapter} from '../../src/interfaces/IEquityMultiplierAdapter.sol';
import {RoundAggregatorMock} from './mocks/RoundAggregatorMock.sol';
import {IssuerModuleMock} from './mocks/IssuerModuleMock.sol';
import {AccessManagerMock} from './mocks/AccessManagerMock.sol';

// Casts below are on test constants and bounded fuzz inputs
// forge-lint: disable-start(unsafe-typecast)
contract EquityMultiplierAdapterTest is Test {
  uint256 internal constant WAD = 1e18;
  uint256 internal constant T0 = 1_790_000_000;
  int256 internal constant SHARE = 230e8;
  uint256 internal constant MAX_STEP = 0.01e18;

  RoundAggregatorMock public feed;
  IssuerModuleMock public module;
  AccessManagerMock public manager;
  EquityMultiplierAdapter public adapter;

  address public token = makeAddr('token');
  address public agent = makeAddr('agent');
  address public council = makeAddr('council');
  address public stranger = makeAddr('stranger');

  function setUp() public {
    vm.warp(T0);
    feed = new RoundAggregatorMock();
    feed.pushRound(SHARE, T0);
    module = new IssuerModuleMock(WAD);
    manager = new AccessManagerMock();

    bytes4[3] memory agentSelectors = [
      IEquityMultiplierAdapter.openGate.selector,
      IEquityMultiplierAdapter.closeGate.selector,
      IEquityMultiplierAdapter.scheduleHold.selector
    ];
    for (uint256 i; i < agentSelectors.length; ++i) {
      manager.setAllowed(agent, agentSelectors[i], true);
      manager.setAllowed(council, agentSelectors[i], true);
    }
    manager.setAllowed(council, IEquityMultiplierAdapter.cancelHold.selector, true);
    manager.setAllowed(council, IEquityMultiplierAdapter.overrideRelease.selector, true);

    adapter = _deploy(MAX_STEP);
  }

  // ---------------------------------------------------------------------------
  // Constructor
  // ---------------------------------------------------------------------------

  function test_constructor() public {
    vm.expectEmit();
    emit IEquityMultiplierAdapter.AcceptedUpdated(0, WAD);
    EquityMultiplierAdapter a = _deploy(MAX_STEP);

    assertEq(a.accepted(), WAD);
    assertEq(a.storedAccepted(), WAD);
    assertEq(a.decimals(), 8);
    assertEq(a.description(), 'TEST / USD');
    assertEq(a.shareFeed(), address(feed));
    assertEq(a.issuerModule(), address(module));
    assertEq(a.token(), token);
    assertEq(a.authority(), address(manager));
    assertEq(a.MAX_STEP(), MAX_STEP);
    assertEq(a.MAX_STEP_CEILING(), 0.01e18);
    assertEq(a.MIN_GATE_GAP(), 20 days);
    assertEq(a.MAX_GATE_DURATION(), 7 days);
    assertEq(a.MAX_HOLD_DURATION(), 4 days);
    assertEq(a.MIN_HOLD_NOTICE(), 24 hours);
    assertEq(a.RELEASE_BAND(), 0.15e18);
    assertEq(a.RATIO_TOLERANCE(), 1e14);
    assertEq(a.MAX_ROUND_WALK(), 64);
    assertEq(a.latestAnswer(), SHARE);
    _assertHoldStatus(a, false, false);
    _assertGate(a, 0, 0, 0);
    _assertHold(a, 0, 0, 0, 0);
  }

  function test_constructor_decimalsFromFeed() public {
    feed.setDecimals(18);
    assertEq(_deploy(MAX_STEP).decimals(), 18);
  }

  function test_constructor_zeroAddresses() public {
    for (uint256 i; i < 4; ++i) {
      IEquityMultiplierAdapter.EquityMultiplierAdapterParams memory p = _params(MAX_STEP);
      if (i == 0) p.authority = address(0);
      if (i == 1) p.shareFeed = address(0);
      if (i == 2) p.issuerModule = address(0);
      if (i == 3) p.token = address(0);
      vm.expectRevert(IEquityMultiplierAdapter.ZeroAddress.selector);
      new EquityMultiplierAdapter(p);
    }
  }

  function test_constructor_maxStepAboveCeiling() public {
    vm.expectRevert(IEquityMultiplierAdapter.InvalidMaxStep.selector);
    _deploy(0.01e18 + 1);
  }

  function test_constructor_zeroMultiplier() public {
    module.setMultiplier(0);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidMultiplier.selector);
    _deploy(MAX_STEP);
  }

  function test_constructor_moduleReverts() public {
    module.setMultiplierReverts(true);
    vm.expectRevert('MULTIPLIER_REVERTS');
    _deploy(MAX_STEP);
  }

  function test_constructor_flagged() public {
    module.setFlagged(true);
    vm.expectRevert(IEquityMultiplierAdapter.IssuerFlagged.selector);
    _deploy(MAX_STEP);
  }

  function test_constructor_invalidShare() public {
    feed.setLatestAnswer(0);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidSharePrice.selector);
    _deploy(MAX_STEP);

    feed.setLatestAnswer(-1);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidSharePrice.selector);
    _deploy(MAX_STEP);
  }

  function test_constructor_zeroMaxStep() public {
    EquityMultiplierAdapter a = _deploy(0);
    assertEq(a.MAX_STEP(), 0);
    vm.startPrank(agent);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidStep.selector);
    a.openGate(1, uint64(block.timestamp + 1 days));
    vm.expectRevert(IEquityMultiplierAdapter.InvalidStep.selector);
    a.openGate(MAX_STEP, uint64(block.timestamp + 1 days));
    vm.stopPrank();
  }

  // ---------------------------------------------------------------------------
  // Read path
  // ---------------------------------------------------------------------------

  function test_read_noGateIgnoresMultiplier() public {
    assertEq(adapter.latestAnswer(), SHARE);

    uint256[3] memory ms = [uint256(1.005e18), 0.99e18, 8e18];
    for (uint256 i; i < ms.length; ++i) {
      module.setMultiplier(ms[i]);
      assertEq(adapter.accepted(), WAD);
      assertEq(adapter.latestAnswer(), SHARE);
    }
  }

  function test_read_shareFeedReverts() public {
    feed.setReverts(true);
    vm.expectRevert('FEED_REVERTS');
    adapter.latestAnswer();
  }

  function test_read_invalidShare() public {
    feed.setLatestAnswer(0);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidSharePrice.selector);
    adapter.latestAnswer();

    feed.setLatestAnswer(-1);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidSharePrice.selector);
    adapter.latestAnswer();
  }

  function test_read_moduleFailureKeepsA() public {
    _checkModuleFailures();
    _openGate(MAX_STEP, 1 days);
    module.setMultiplier(1.005e18);
    assertEq(adapter.accepted(), 1.005e18);
    _checkModuleFailures();
  }

  function _checkModuleFailures() internal {
    module.setMultiplierReverts(true);
    _assertPrice(WAD);
    module.setMultiplierReverts(false);

    module.setFlaggedReverts(true);
    _assertPrice(WAD);
    module.setFlaggedReverts(false);

    uint256 m = module.multiplier(token);
    module.setMultiplier(0);
    _assertPrice(WAD);
    module.setMultiplier(m);
  }

  // ---------------------------------------------------------------------------
  // Gate
  // ---------------------------------------------------------------------------

  function test_openGate_unauthorized() public {
    vm.prank(stranger);
    vm.expectRevert(
      abi.encodeWithSelector(IAccessManaged.AccessManagedUnauthorized.selector, stranger)
    );
    adapter.openGate(MAX_STEP, uint64(block.timestamp + 1 days));
  }

  function test_openGate_invalidStep() public {
    vm.startPrank(agent);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidStep.selector);
    adapter.openGate(0, uint64(block.timestamp + 1 days));
    vm.expectRevert(IEquityMultiplierAdapter.InvalidStep.selector);
    adapter.openGate(MAX_STEP + 1, uint64(block.timestamp + 1 days));
    vm.stopPrank();
  }

  function test_openGate_invalidExpiry() public {
    vm.startPrank(agent);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidExpiry.selector);
    adapter.openGate(MAX_STEP, uint64(block.timestamp));
    vm.expectRevert(IEquityMultiplierAdapter.InvalidExpiry.selector);
    adapter.openGate(MAX_STEP, uint64(block.timestamp - 1));
    vm.expectRevert(IEquityMultiplierAdapter.InvalidExpiry.selector);
    adapter.openGate(MAX_STEP, uint64(block.timestamp + 7 days + 1));
    adapter.openGate(MAX_STEP, uint64(block.timestamp + 7 days));
    vm.stopPrank();
  }

  function test_openGate_alreadyOpen() public {
    _openGate(MAX_STEP, 1 days);
    vm.prank(council);
    vm.expectRevert(IEquityMultiplierAdapter.GateAlreadyOpen.selector);
    adapter.openGate(MAX_STEP, uint64(block.timestamp + 1 days));
  }

  function test_openGate_gap() public {
    uint256 openedAt = block.timestamp;
    _openGate(MAX_STEP, 1 days);
    vm.prank(agent);
    adapter.closeGate();

    vm.warp(openedAt + 20 days - 1);
    vm.prank(agent);
    vm.expectRevert(
      abi.encodeWithSelector(IEquityMultiplierAdapter.GateTooSoon.selector, openedAt + 20 days)
    );
    adapter.openGate(MAX_STEP, uint64(block.timestamp + 1 days));

    vm.warp(openedAt + 20 days);
    _openGate(MAX_STEP, 1 days);
    (, uint64 newOpenedAt, ) = adapter.getGate();
    assertEq(newOpenedAt, openedAt + 20 days);
  }

  function test_openGate_councilExemptFromGap() public {
    _openGate(MAX_STEP, 1 days);
    vm.prank(agent);
    adapter.closeGate();

    vm.warp(block.timestamp + 1 hours);
    vm.prank(council);
    adapter.openGate(MAX_STEP, uint64(block.timestamp + 1 days));
    _assertGate(adapter, MAX_STEP, block.timestamp, block.timestamp + 1 days);
  }

  function test_openGate_success() public {
    uint64 expiresAt = uint64(block.timestamp + 3 days);
    vm.expectEmit(address(adapter));
    emit IEquityMultiplierAdapter.GateOpened(0.005e18, expiresAt);
    vm.prank(agent);
    adapter.openGate(0.005e18, expiresAt);
    _assertGate(adapter, 0.005e18, block.timestamp, expiresAt);
  }

  function test_gate_bounds() public {
    _openGate(MAX_STEP, 1 days);

    module.setMultiplier(WAD + 1);
    assertEq(adapter.accepted(), WAD + 1);

    module.setMultiplier(1.01e18);
    assertEq(adapter.accepted(), 1.01e18);
    assertEq(adapter.latestAnswer(), int256((uint256(SHARE) * 1.01e18) / WAD));

    module.setMultiplier(1.01e18 + 1);
    assertEq(adapter.accepted(), WAD);
    assertEq(adapter.latestAnswer(), SHARE);

    module.setMultiplier(WAD);
    assertEq(adapter.accepted(), WAD);

    module.setMultiplier(WAD - 1);
    assertEq(adapter.accepted(), WAD);
    assertEq(adapter.storedAccepted(), WAD);
  }

  function test_gate_flag() public {
    _openGate(MAX_STEP, 1 days);
    module.setMultiplier(1.005e18);
    module.setFlagged(true);
    assertEq(adapter.accepted(), WAD);
    module.setFlagged(false);
    assertEq(adapter.accepted(), 1.005e18);
  }

  function test_gate_expiry() public {
    _openGate(MAX_STEP, 1 days);
    module.setMultiplier(1.005e18);
    vm.warp(block.timestamp + 1 days - 1);
    assertEq(adapter.accepted(), 1.005e18);
    vm.warp(block.timestamp + 1);
    assertEq(adapter.accepted(), WAD);
    assertEq(adapter.latestAnswer(), SHARE);
  }

  function test_gate_secondRiseBeyondStep() public {
    _openGate(MAX_STEP, 1 days);
    module.setMultiplier(1.005e18);
    assertEq(adapter.accepted(), 1.005e18);
    module.setMultiplier(1.0101e18);
    assertEq(adapter.accepted(), WAD);
  }

  function test_gate_ignoredWhileHolding() public {
    _openGate(MAX_STEP, 1 days);
    vm.prank(council);
    adapter.scheduleHold(uint64(block.timestamp), uint64(block.timestamp + 1 hours), WAD);
    module.setMultiplier(1.005e18);
    assertEq(adapter.accepted(), WAD);
    assertEq(adapter.latestAnswer(), SHARE);
  }

  function test_gate_honouredWhileHoldScheduled() public {
    _openGate(MAX_STEP, 3 days);
    _scheduleHold(agent, 1 days, 1 days, WAD);
    module.setMultiplier(1.005e18);
    assertEq(adapter.accepted(), 1.005e18);
    vm.warp(block.timestamp + 1 days);
    assertEq(adapter.accepted(), WAD);
  }

  function test_closeGate_noGate() public {
    vm.prank(agent);
    vm.expectRevert(IEquityMultiplierAdapter.NoGate.selector);
    adapter.closeGate();
  }

  function test_closeGate_strangerBeforeExpiry() public {
    _openGate(MAX_STEP, 1 days);
    vm.prank(stranger);
    vm.expectRevert(
      abi.encodeWithSelector(IAccessManaged.AccessManagedUnauthorized.selector, stranger)
    );
    adapter.closeGate();
  }

  function test_closeGate_agentBeforeExpirySaves() public {
    uint256 openedAt = block.timestamp;
    _openGate(MAX_STEP, 1 days);
    module.setMultiplier(1.005e18);

    vm.expectEmit(address(adapter));
    emit IEquityMultiplierAdapter.AcceptedUpdated(WAD, 1.005e18);
    vm.expectEmit(address(adapter));
    emit IEquityMultiplierAdapter.GateClosed(1.005e18);
    vm.prank(agent);
    adapter.closeGate();

    assertEq(adapter.storedAccepted(), 1.005e18);
    assertEq(adapter.accepted(), 1.005e18);
    _assertGate(adapter, 0, openedAt, 0);
    assertEq(adapter.latestAnswer(), int256((uint256(SHARE) * 1.005e18) / WAD));
  }

  function test_closeGate_strangerAtExpirySaves() public {
    _openGate(MAX_STEP, 1 days);
    module.setMultiplier(1.005e18);
    vm.warp(block.timestamp + 1 days);
    assertEq(adapter.accepted(), WAD);

    vm.prank(stranger);
    adapter.closeGate();
    assertEq(adapter.storedAccepted(), 1.005e18);
  }

  function test_closeGate_noSave() public {
    uint256[4] memory cases = [uint256(0), 1, 2, 3];
    for (uint256 i; i < cases.length; ++i) {
      uint256 snap = vm.snapshotState();
      _openGate(MAX_STEP, 1 days);
      if (i == 0) module.setMultiplier(1.02e18); // out of range
      if (i == 1) module.setMultiplier(0.99e18); // m dropped
      if (i == 2) {
        module.setMultiplier(1.005e18);
        module.setFlagged(true);
      }
      if (i == 3) {
        module.setMultiplier(1.005e18);
        module.setMultiplierReverts(true);
      }

      vm.expectEmit(address(adapter));
      emit IEquityMultiplierAdapter.GateClosed(WAD);
      vm.prank(agent);
      adapter.closeGate();
      assertEq(adapter.storedAccepted(), WAD);
      _assertGate(adapter, 0, block.timestamp, 0);
      vm.revertToState(snap);
    }
  }

  function test_closeGate_keepsGap() public {
    uint256 openedAt = block.timestamp;
    _openGate(MAX_STEP, 1 days);
    vm.warp(block.timestamp + 1 days);
    vm.prank(stranger);
    adapter.closeGate();

    vm.prank(agent);
    vm.expectRevert(
      abi.encodeWithSelector(IEquityMultiplierAdapter.GateTooSoon.selector, openedAt + 20 days)
    );
    adapter.openGate(MAX_STEP, uint64(block.timestamp + 1 days));
  }

  function test_fuzz_gateBounds(uint256 a, uint256 m, uint256 step) public {
    a = bound(a, 1, 1e30);
    m = bound(m, 0, 2e30);
    step = bound(step, 1, MAX_STEP);
    module.setMultiplier(a);
    EquityMultiplierAdapter ad = _deploy(MAX_STEP);
    vm.prank(agent);
    ad.openGate(step, uint64(block.timestamp + 1 days));

    module.setMultiplier(m);
    uint256 acc = ad.accepted();
    assertTrue(acc == a || acc == m);
    assertGe(acc, a);
    assertLe(acc, a + (a * step) / WAD);
  }

  function test_fuzz_latestAnswerPositiveOrReverts(int256 share, uint256 m, bool gate) public {
    module.setMultiplier(bound(m, 1, 1e36));
    if (gate) _openGate(MAX_STEP, 1 days);
    feed.setLatestAnswer(share);
    try adapter.latestAnswer() returns (int256 price) {
      assertGt(price, 0);
    } catch {}
  }

  // ---------------------------------------------------------------------------
  // scheduleHold
  // ---------------------------------------------------------------------------

  function test_scheduleHold_unauthorized() public {
    vm.prank(stranger);
    vm.expectRevert(
      abi.encodeWithSelector(IAccessManaged.AccessManagedUnauthorized.selector, stranger)
    );
    adapter.scheduleHold(uint64(block.timestamp + 1 days), uint64(block.timestamp + 1 days), WAD);
  }

  function test_scheduleHold_agentNotice() public {
    uint64 at = uint64(block.timestamp + 24 hours - 1);
    vm.prank(agent);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidHoldParams.selector);
    adapter.scheduleHold(at, at, WAD);

    at = uint64(block.timestamp + 24 hours);
    vm.expectEmit(address(adapter));
    emit IEquityMultiplierAdapter.HoldScheduled(at, at + 8 hours, 8e18);
    vm.prank(agent);
    adapter.scheduleHold(at, at + 8 hours, 8e18);
    _assertHold(adapter, at, at + 8 hours, 8e18, 0);
    _assertHoldStatus(adapter, false, false);
  }

  function test_scheduleHold_councilNow() public {
    uint64 at = uint64(block.timestamp);
    vm.prank(council);
    adapter.scheduleHold(at, at, 8e18);
    _assertHold(adapter, at, at, 8e18, 0);
    _assertHoldStatus(adapter, true, false);
  }

  function test_scheduleHold_invalidParams() public {
    uint64 at = uint64(block.timestamp + 2 days);
    vm.startPrank(council);
    _expectInvalidHold(uint64(block.timestamp - 1), uint64(block.timestamp), WAD);
    _expectInvalidHold(at, at - 1, WAD);
    _expectInvalidHold(at, at + 4 days + 1, WAD);
    _expectInvalidHold(at, at, 0);
    _expectInvalidHold(at, at, uint256(type(uint128).max) + 1);
    adapter.scheduleHold(at, at + 4 days, type(uint128).max);
    vm.stopPrank();
  }

  function test_scheduleHold_twice() public {
    _scheduleHold(agent, 1 days, 0, WAD);
    vm.prank(council);
    vm.expectRevert(IEquityMultiplierAdapter.HoldAlreadyScheduled.selector);
    adapter.scheduleHold(uint64(block.timestamp), uint64(block.timestamp), WAD);
  }

  function test_scheduleHold_resetsReleased() public {
    _immediateHoldAndRelease();
    _assertHoldStatus(adapter, false, true);
    _scheduleHold(agent, 1 days, 0, WAD);
    _assertHoldStatus(adapter, false, false);
  }

  // ---------------------------------------------------------------------------
  // Held price
  // ---------------------------------------------------------------------------

  function test_hold_beforeStartIsLive() public {
    _scheduleHold(agent, 1 days, 8 hours, 8e18);
    vm.warp(block.timestamp + 1 days - 1);
    feed.setLatestAnswer(240e8);
    assertEq(adapter.latestAnswer(), 240e8);
    _assertHoldStatus(adapter, false, false);
  }

  function test_hold_latestRoundQualifies() public {
    uint64 at = _scheduleHold(agent, 1 days, 8 hours, 8e18);
    feed.pushRound(240e8, at - 10);
    vm.warp(at + 1 hours);
    _assertHoldStatus(adapter, true, false);
    assertEq(adapter.latestAnswer(), 240e8);
  }

  function test_hold_oneRoundBack() public {
    uint64 at = _scheduleHold(agent, 1 days, 8 hours, 8e18);
    feed.pushRound(240e8, at - 10);
    feed.pushRound(30e8, at + 5);
    vm.warp(at + 1 hours);
    assertEq(adapter.latestAnswer(), 240e8);
  }

  function test_hold_threeRoundsBack() public {
    uint64 at = _scheduleHold(agent, 1 days, 8 hours, 8e18);
    feed.pushRound(240e8, at - 10);
    feed.pushRound(30e8, at + 1);
    feed.pushRound(31e8, at + 2);
    feed.pushRound(32e8, at + 3);
    vm.warp(at + 1 hours);
    assertEq(adapter.latestAnswer(), 240e8);
  }

  function test_hold_roundAtStartCounts() public {
    uint64 at = _scheduleHold(agent, 1 days, 8 hours, 8e18);
    feed.pushRound(240e8, at - 10);
    feed.pushRound(245e8, at);
    feed.pushRound(30e8, at + 1);
    vm.warp(at + 1 hours);
    assertEq(adapter.latestAnswer(), 245e8);
  }

  function test_hold_walkCap() public {
    uint64 at = _scheduleHold(agent, 1 days, 8 hours, 8e18);
    feed.pushRound(240e8, at);
    for (uint256 i = 1; i <= 64; ++i) feed.pushRound(30e8, at + i);
    vm.warp(at + 1 hours);
    assertEq(adapter.latestAnswer(), 240e8);

    feed.pushRound(30e8, at + 65);
    vm.expectRevert(IEquityMultiplierAdapter.HeldShareUnavailable.selector);
    adapter.latestAnswer();
  }

  function test_hold_missingRoundZeros() public {
    uint64 at = _scheduleHold(agent, 1 days, 8 hours, 8e18);
    feed.pushRound(240e8, at - 10);
    uint80 mid = feed.pushRound(30e8, at + 1);
    feed.pushRound(31e8, at + 2);
    vm.warp(at + 1 hours);
    vm.mockCall(
      address(feed),
      abi.encodeCall(RoundAggregatorMock.getRoundData, (mid)),
      abi.encode(uint80(0), int256(0), uint256(0), uint256(0), uint80(0))
    );
    vm.expectRevert(IEquityMultiplierAdapter.HeldShareUnavailable.selector);
    adapter.latestAnswer();
  }

  function test_hold_missingRoundReverts() public {
    uint64 at = _scheduleHold(agent, 1 days, 8 hours, 8e18);
    feed.pushRound(240e8, at - 10);
    uint80 mid = feed.pushRound(30e8, at + 1);
    feed.pushRound(31e8, at + 2);
    vm.warp(at + 1 hours);
    vm.mockCallRevert(
      address(feed),
      abi.encodeCall(RoundAggregatorMock.getRoundData, (mid)),
      'No data present'
    );
    vm.expectRevert(IEquityMultiplierAdapter.HeldShareUnavailable.selector);
    adapter.latestAnswer();
  }

  function test_hold_phaseStart() public {
    uint64 at = _scheduleHold(agent, 1 days, 8 hours, 8e18);
    feed.pushRound(240e8, at - 10);
    feed.setPhase(2);
    feed.pushRound(30e8, at + 1);
    vm.warp(at + 1 hours);
    vm.expectRevert(IEquityMultiplierAdapter.HeldShareUnavailable.selector);
    adapter.latestAnswer();

    feed.pushRound(31e8, at + 2);
    vm.expectRevert(IEquityMultiplierAdapter.HeldShareUnavailable.selector);
    adapter.latestAnswer();
  }

  function test_hold_heldPriceIgnoresLiveShareAndM() public {
    _closeGateAt(1.005e18);
    uint64 at = _scheduleHold(agent, 1 days, 8 hours, 8e18);
    feed.pushRound(240e8, at - 10);
    vm.warp(at);
    int256 held = int256((uint256(240e8) * 1.005e18) / WAD);
    assertEq(adapter.latestAnswer(), held);

    vm.warp(at + 1);
    feed.setLatestAnswer(30e8);
    module.setMultiplier(8e18);
    assertEq(adapter.accepted(), 1.005e18);
    assertEq(adapter.latestAnswer(), held);

    adapter.snapshotHold(0);
    feed.setReverts(true);
    assertEq(adapter.latestAnswer(), held);
  }

  // ---------------------------------------------------------------------------
  // snapshotHold
  // ---------------------------------------------------------------------------

  function test_snapshotHold_noHold() public {
    vm.expectRevert(IEquityMultiplierAdapter.NoHold.selector);
    adapter.snapshotHold(0);
  }

  function test_snapshotHold_notStarted() public {
    _scheduleHold(agent, 1 days, 0, WAD);
    vm.expectRevert(IEquityMultiplierAdapter.HoldNotStarted.selector);
    adapter.snapshotHold(0);
  }

  function test_snapshotHold_walk() public {
    (uint64 at, uint80 qualifying) = _holdWithRounds();
    vm.expectEmit(address(adapter));
    emit IEquityMultiplierAdapter.HoldSnapshotted(qualifying, 240e8);
    vm.prank(stranger);
    adapter.snapshotHold(0);
    _assertHold(adapter, at, at + 8 hours, 8e18, 240e8);

    feed.setReverts(true);
    assertEq(adapter.latestAnswer(), 240e8);
  }

  function test_snapshotHold_validHint() public {
    (uint64 at, uint80 qualifying) = _holdWithRounds();
    vm.expectEmit(address(adapter));
    emit IEquityMultiplierAdapter.HoldSnapshotted(qualifying, 240e8);
    adapter.snapshotHold(qualifying);
    _assertHold(adapter, at, at + 8 hours, 8e18, 240e8);
  }

  function test_snapshotHold_hintTooNew() public {
    (, uint80 qualifying) = _holdWithRounds();
    vm.expectRevert(IEquityMultiplierAdapter.InvalidRoundHint.selector);
    adapter.snapshotHold(qualifying + 1);
  }

  function test_snapshotHold_hintTooOld() public {
    (, uint80 qualifying) = _holdWithRounds();
    vm.expectRevert(IEquityMultiplierAdapter.InvalidRoundHint.selector);
    adapter.snapshotHold(qualifying - 1);
  }

  function test_snapshotHold_hintIsLatest() public {
    uint64 at = _scheduleHold(agent, 1 days, 8 hours, 8e18);
    uint80 latest = feed.pushRound(240e8, at - 10);
    vm.warp(at + 1 hours);
    adapter.snapshotHold(latest);
    _assertHold(adapter, at, at + 8 hours, 8e18, 240e8);
  }

  function test_snapshotHold_nextRoundMissingMeansLatest() public {
    (uint64 at, uint80 qualifying) = _holdWithRounds();
    vm.mockCall(
      address(feed),
      abi.encodeCall(RoundAggregatorMock.getRoundData, (qualifying + 1)),
      abi.encode(uint80(0), int256(0), uint256(0), uint256(0), uint80(0))
    );
    adapter.snapshotHold(qualifying);
    _assertHold(adapter, at, at + 8 hours, 8e18, 240e8);
  }

  function test_snapshotHold_nonexistentHint() public {
    (, uint80 qualifying) = _holdWithRounds();
    uint80 latest = feed.latestId();
    vm.expectRevert(IEquityMultiplierAdapter.InvalidRoundHint.selector);
    adapter.snapshotHold(latest + 1);

    // a round of another phase
    vm.expectRevert(IEquityMultiplierAdapter.InvalidRoundHint.selector);
    adapter.snapshotHold(qualifying + (uint80(1) << 64));

    // a round the feed reverts on
    vm.mockCallRevert(
      address(feed),
      abi.encodeCall(RoundAggregatorMock.getRoundData, (qualifying)),
      'No data present'
    );
    vm.expectRevert(IEquityMultiplierAdapter.InvalidRoundHint.selector);
    adapter.snapshotHold(qualifying);
  }

  function test_snapshotHold_previousPhaseHint() public {
    uint64 at = _scheduleHold(agent, 1 days, 8 hours, 8e18);
    uint80 oldPhaseRound = feed.pushRound(240e8, at - 10);
    feed.setPhase(2);
    feed.pushRound(30e8, at + 1);
    vm.warp(at + 1 hours);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidRoundHint.selector);
    adapter.snapshotHold(oldPhaseRound);
  }

  function test_snapshotHold_twice() public {
    _holdWithRounds();
    adapter.snapshotHold(0);
    vm.expectRevert(IEquityMultiplierAdapter.AlreadySnapshotted.selector);
    adapter.snapshotHold(0);
  }

  function test_snapshotHold_unblocksWalkCap() public {
    uint64 at = _scheduleHold(agent, 1 days, 8 hours, 8e18);
    uint80 qualifying = feed.pushRound(240e8, at);
    for (uint256 i = 1; i <= 70; ++i) feed.pushRound(30e8, at + i);
    vm.warp(at + 1 hours);

    vm.expectRevert(IEquityMultiplierAdapter.HeldShareUnavailable.selector);
    adapter.snapshotHold(0);
    adapter.snapshotHold(qualifying);
    assertEq(adapter.latestAnswer(), 240e8);
  }

  // ---------------------------------------------------------------------------
  // hold()
  // ---------------------------------------------------------------------------

  function test_hold_notFlagged() public {
    vm.expectRevert(IEquityMultiplierAdapter.IssuerNotFlagged.selector);
    adapter.hold();
  }

  function test_hold_moduleUnreadable() public {
    module.setFlagged(true);
    module.setMultiplierReverts(true);
    vm.expectRevert(IEquityMultiplierAdapter.IssuerNotFlagged.selector);
    adapter.hold();

    module.setMultiplierReverts(false);
    module.setFlaggedReverts(true);
    vm.expectRevert(IEquityMultiplierAdapter.IssuerNotFlagged.selector);
    adapter.hold();
  }

  function test_hold_existingRecord() public {
    _scheduleHold(agent, 1 days, 0, WAD);
    module.setFlagged(true);
    vm.expectRevert(IEquityMultiplierAdapter.HoldAlreadyScheduled.selector);
    adapter.hold();
  }

  function test_hold_success() public {
    module.setFlagged(true);
    vm.expectEmit(address(adapter));
    emit IEquityMultiplierAdapter.HoldStarted(uint64(block.timestamp), SHARE);
    vm.prank(stranger);
    adapter.hold();

    _assertHold(adapter, block.timestamp, block.timestamp, WAD, SHARE);
    _assertHoldStatus(adapter, true, false);

    feed.setLatestAnswer(30e8);
    assertEq(adapter.latestAnswer(), SHARE);
  }

  function test_hold_releaseUnchangedM() public {
    _immediateHoldAndRelease();
    assertEq(adapter.storedAccepted(), WAD);
    _assertHold(adapter, 0, 0, 0, 0);
    _assertHoldStatus(adapter, false, true);
  }

  function test_hold_releaseChangedM() public {
    module.setFlagged(true);
    adapter.hold();
    module.setFlagged(false);
    module.setMultiplier(8e18);
    feed.setLatestAnswer(SHARE / 8);
    vm.expectRevert(
      abi.encodeWithSelector(IEquityMultiplierAdapter.MultiplierMismatch.selector, 8e18, WAD)
    );
    adapter.release();
  }

  // ---------------------------------------------------------------------------
  // release()
  // ---------------------------------------------------------------------------

  function test_release_noHold() public {
    vm.expectRevert(IEquityMultiplierAdapter.NoHold.selector);
    adapter.release();
  }

  function test_release_notStarted() public {
    _scheduleHold(agent, 1 days, 0, WAD);
    vm.expectRevert(IEquityMultiplierAdapter.HoldNotStarted.selector);
    adapter.release();
  }

  function test_release_tooEarly() public {
    uint64 at = _scheduleHold(agent, 1 days, 8 hours, 8e18);
    vm.warp(at + 8 hours - 1);
    vm.expectRevert(IEquityMultiplierAdapter.ReleaseTooEarly.selector);
    adapter.release();
  }

  function test_release_issuerUnreadable() public {
    _splitReady(8e18);
    module.setMultiplierReverts(true);
    vm.expectRevert(IEquityMultiplierAdapter.IssuerUnreadable.selector);
    adapter.release();

    module.setMultiplierReverts(false);
    module.setMultiplier(0);
    vm.expectRevert(IEquityMultiplierAdapter.IssuerUnreadable.selector);
    adapter.release();
  }

  function test_release_issuerFlagged() public {
    _splitReady(8e18);
    module.setFlagged(true);
    vm.expectRevert(IEquityMultiplierAdapter.IssuerFlagged.selector);
    adapter.release();
  }

  function test_release_multiplierMismatch() public {
    _splitReady(8e18);
    module.setMultiplier(WAD);
    vm.expectRevert(
      abi.encodeWithSelector(IEquityMultiplierAdapter.MultiplierMismatch.selector, WAD, 8e18)
    );
    adapter.release();

    module.setMultiplier(8.0016e18); // A × k × 1.0002
    vm.expectRevert(
      abi.encodeWithSelector(IEquityMultiplierAdapter.MultiplierMismatch.selector, 8.0016e18, 8e18)
    );
    adapter.release();
  }

  function test_release_priceOutsideBand() public {
    _splitReady(8e18);
    // held 230e8; +15.1% and -15.1% after the 8-for-1 split
    int256 up = (SHARE * 1.151e18) / 8e18;
    feed.setLatestAnswer(up);
    vm.expectRevert(
      abi.encodeWithSelector(
        IEquityMultiplierAdapter.PriceOutsideBand.selector,
        uint256(up) * 8,
        uint256(SHARE)
      )
    );
    adapter.release();

    int256 down = (SHARE * 0.849e18) / 8e18;
    feed.setLatestAnswer(down);
    vm.expectRevert(
      abi.encodeWithSelector(
        IEquityMultiplierAdapter.PriceOutsideBand.selector,
        uint256(down) * 8,
        uint256(SHARE)
      )
    );
    adapter.release();
  }

  function test_release_shareFeedReverts() public {
    _splitReady(8e18);
    adapter.snapshotHold(0);
    feed.setReverts(true);
    vm.expectRevert('FEED_REVERTS');
    adapter.release();
  }

  function test_release_forwardSplit() public {
    _splitReady(8e18);
    vm.expectEmit(address(adapter));
    emit IEquityMultiplierAdapter.AcceptedUpdated(WAD, 8e18);
    vm.expectEmit(address(adapter));
    emit IEquityMultiplierAdapter.HoldReleased(8e18);
    vm.prank(stranger);
    adapter.release();

    assertEq(adapter.storedAccepted(), 8e18);
    assertEq(adapter.accepted(), 8e18);
    _assertHold(adapter, 0, 0, 0, 0);
    _assertHoldStatus(adapter, false, true);
    assertEq(adapter.latestAnswer(), int256((uint256(SHARE / 8) * 8e18) / WAD));
  }

  function test_release_reverseSplit() public {
    _splitReady(0.1e18);
    adapter.release();
    assertEq(adapter.storedAccepted(), 0.1e18);
    assertEq(adapter.latestAnswer(), SHARE);
  }

  function test_release_ratioTolerance() public {
    _splitReady(8e18);
    feed.setLatestAnswer(SHARE / 8);
    uint256 snap = vm.snapshotState();

    module.setMultiplier(8e18 + 8e14 + 1);
    vm.expectRevert(
      abi.encodeWithSelector(
        IEquityMultiplierAdapter.MultiplierMismatch.selector,
        8e18 + 8e14 + 1,
        8e18
      )
    );
    adapter.release();

    module.setMultiplier(8e18 + 8e14);
    adapter.release();
    assertEq(adapter.storedAccepted(), 8e18 + 8e14);

    vm.revertToState(snap);
    module.setMultiplier(8e18 - 8e14);
    adapter.release();
    assertEq(adapter.storedAccepted(), 8e18 - 8e14);
  }

  function test_release_bandEdges() public {
    _splitReady(8e18);
    uint256 snap = vm.snapshotState();

    feed.setLatestAnswer(3306250000); // × 8 = 264.5e8 = held × 1.15
    adapter.release();
    assertEq(adapter.storedAccepted(), 8e18);

    vm.revertToState(snap);
    feed.setLatestAnswer(2443750000); // × 8 = 195.5e8 = held × 0.85
    adapter.release();
    assertEq(adapter.storedAccepted(), 8e18);
  }

  function test_release_afterLapse() public {
    uint64 at = _splitReady(8e18);
    vm.warp(at + 4 days);
    _assertHoldStatus(adapter, false, false);
    adapter.release();
    assertEq(adapter.storedAccepted(), 8e18);
    _assertHoldStatus(adapter, false, true);
  }

  function test_fuzz_splitRelease(uint256 k, int256 noiseBps) public {
    k = bound(k, WAD / 50, 50 * WAD);
    noiseBps = bound(noiseBps, -1490, 1490);
    _splitReady(k);
    int256 share = (SHARE * int256(WAD) * (10_000 + noiseBps)) / (int256(k) * 10_000);
    feed.setLatestAnswer(share);
    adapter.release();
    assertEq(adapter.storedAccepted(), k);
    _assertHoldStatus(adapter, false, true);
  }

  // ---------------------------------------------------------------------------
  // Lapse
  // ---------------------------------------------------------------------------

  function test_lapse() public {
    uint64 at = _scheduleHold(agent, 1 days, 8 hours, 8e18);
    vm.warp(at + 4 days - 1);
    _assertHoldStatus(adapter, true, false);
    feed.setLatestAnswer(250e8);
    assertEq(adapter.latestAnswer(), SHARE);

    vm.warp(at + 4 days);
    _assertHoldStatus(adapter, false, false);
    assertEq(adapter.latestAnswer(), 250e8);

    vm.prank(council);
    vm.expectRevert(IEquityMultiplierAdapter.HoldAlreadyScheduled.selector);
    adapter.scheduleHold(uint64(block.timestamp), uint64(block.timestamp), WAD);

    vm.prank(council);
    adapter.cancelHold();
    _assertHold(adapter, 0, 0, 0, 0);
    _scheduleHold(agent, 1 days, 0, WAD);
  }

  // ---------------------------------------------------------------------------
  // cancelHold
  // ---------------------------------------------------------------------------

  function test_cancelHold_unauthorized() public {
    _scheduleHold(agent, 1 days, 0, WAD);
    address[2] memory callers = [stranger, agent];
    for (uint256 i; i < callers.length; ++i) {
      vm.prank(callers[i]);
      vm.expectRevert(
        abi.encodeWithSelector(IAccessManaged.AccessManagedUnauthorized.selector, callers[i])
      );
      adapter.cancelHold();
    }
  }

  function test_cancelHold_noHold() public {
    vm.prank(council);
    vm.expectRevert(IEquityMultiplierAdapter.NoHold.selector);
    adapter.cancelHold();
  }

  function test_cancelHold_scheduledActiveLapsed() public {
    uint256[3] memory offsets = [uint256(0), 1 days, 5 days];
    for (uint256 i; i < offsets.length; ++i) {
      uint256 snap = vm.snapshotState();
      uint64 at = _scheduleHold(agent, 1 days, 8 hours, 8e18);
      vm.warp(at - 1 days + offsets[i]);
      module.setMultiplier(8e18);

      vm.expectEmit(address(adapter));
      emit IEquityMultiplierAdapter.HoldCancelled();
      vm.prank(council);
      adapter.cancelHold();

      _assertHold(adapter, 0, 0, 0, 0);
      _assertHoldStatus(adapter, false, false);
      assertEq(adapter.storedAccepted(), WAD);
      vm.revertToState(snap);
    }
  }

  // ---------------------------------------------------------------------------
  // overrideRelease
  // ---------------------------------------------------------------------------

  function test_overrideRelease_unauthorized() public {
    address[2] memory callers = [stranger, agent];
    for (uint256 i; i < callers.length; ++i) {
      vm.prank(callers[i]);
      vm.expectRevert(
        abi.encodeWithSelector(IAccessManaged.AccessManagedUnauthorized.selector, callers[i])
      );
      adapter.overrideRelease();
    }
  }

  function test_overrideRelease_moduleUnreadable() public {
    module.setMultiplierReverts(true);
    vm.prank(council);
    vm.expectRevert(IEquityMultiplierAdapter.IssuerUnreadable.selector);
    adapter.overrideRelease();
  }

  function test_overrideRelease_withHold() public {
    uint64 at = _scheduleHold(agent, 1 days, 8 hours, 4e18);
    vm.warp(at + 1 hours);
    module.setFlagged(true);
    module.setMultiplier(8e18);

    vm.expectEmit(address(adapter));
    emit IEquityMultiplierAdapter.AcceptedUpdated(WAD, 8e18);
    vm.expectEmit(address(adapter));
    emit IEquityMultiplierAdapter.ReleaseOverridden(8e18);
    vm.prank(council);
    adapter.overrideRelease();

    assertEq(adapter.storedAccepted(), 8e18);
    _assertHold(adapter, 0, 0, 0, 0);
    _assertHoldStatus(adapter, false, true);
  }

  function test_overrideRelease_withoutHold() public {
    module.setMultiplier(0.97e18);
    vm.prank(council);
    adapter.overrideRelease();
    assertEq(adapter.storedAccepted(), 0.97e18);
    _assertHoldStatus(adapter, false, false);
    assertEq(adapter.latestAnswer(), int256((uint256(SHARE) * 0.97e18) / WAD));
  }

  function test_overrideRelease_closesGate() public {
    uint256 openedAt = block.timestamp;
    _openGate(MAX_STEP, 1 days);
    module.setMultiplier(1.02e18);
    vm.prank(council);
    adapter.overrideRelease();
    assertEq(adapter.storedAccepted(), 1.02e18);
    _assertGate(adapter, 0, openedAt, 0);
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  function _params(
    uint256 maxStep
  ) internal view returns (IEquityMultiplierAdapter.EquityMultiplierAdapterParams memory) {
    return
      IEquityMultiplierAdapter.EquityMultiplierAdapterParams({
        authority: address(manager),
        shareFeed: address(feed),
        issuerModule: address(module),
        token: token,
        maxStep: maxStep,
        description: 'TEST / USD'
      });
  }

  function _deploy(uint256 maxStep) internal returns (EquityMultiplierAdapter) {
    return new EquityMultiplierAdapter(_params(maxStep));
  }

  function _openGate(uint256 step, uint256 duration) internal {
    vm.prank(agent);
    adapter.openGate(step, uint64(block.timestamp + duration));
  }

  /// @dev Opens a gate, accepts m and closes it, so A = m
  function _closeGateAt(uint256 m) internal {
    _openGate(MAX_STEP, 1 days);
    module.setMultiplier(m);
    vm.prank(agent);
    adapter.closeGate();
    assertEq(adapter.storedAccepted(), m);
  }

  function _scheduleHold(
    address caller,
    uint256 notice,
    uint256 releaseDelay,
    uint256 k
  ) internal returns (uint64 at) {
    at = uint64(block.timestamp + notice);
    vm.prank(caller);
    adapter.scheduleHold(at, at + uint64(releaseDelay), k);
  }

  /// @dev Hold with rounds at at - 20 (230), at - 10 (240, qualifying), at + 10 (30), at + 20 (31)
  function _holdWithRounds() internal returns (uint64 at, uint80 qualifying) {
    at = _scheduleHold(agent, 1 days, 8 hours, 8e18);
    feed.pushRound(SHARE, at - 20);
    qualifying = feed.pushRound(240e8, at - 10);
    feed.pushRound(30e8, at + 10);
    feed.pushRound(31e8, at + 20);
    vm.warp(at + 1 hours);
  }

  /// @dev Hold with ratio k scheduled, now at its release time, m = A × k, share = held ÷ k
  function _splitReady(uint256 k) internal returns (uint64 at) {
    at = _scheduleHold(agent, 1 days, 8 hours, k);
    vm.warp(at + 8 hours);
    module.setMultiplier(k);
    feed.setLatestAnswer(int256((uint256(SHARE) * WAD) / k));
  }

  function _immediateHoldAndRelease() internal {
    module.setFlagged(true);
    adapter.hold();
    module.setFlagged(false);
    adapter.release();
  }

  function _expectInvalidHold(uint64 at, uint64 releaseAfter, uint256 k) internal {
    vm.expectRevert(IEquityMultiplierAdapter.InvalidHoldParams.selector);
    adapter.scheduleHold(at, releaseAfter, k);
  }

  function _assertPrice(uint256 multiplier) internal view {
    assertEq(adapter.accepted(), multiplier);
    assertEq(adapter.latestAnswer(), int256((uint256(SHARE) * multiplier) / WAD));
  }

  function _assertHoldStatus(EquityMultiplierAdapter a, bool holding, bool released) internal view {
    (bool h, bool r) = a.holdStatus();
    assertEq(h, holding, 'holding');
    assertEq(r, released, 'released');
  }

  function _assertGate(
    EquityMultiplierAdapter a,
    uint256 step,
    uint256 openedAt,
    uint256 expiresAt
  ) internal view {
    (uint256 s, uint64 o, uint64 e) = a.getGate();
    assertEq(s, step, 'step');
    assertEq(o, openedAt, 'openedAt');
    assertEq(e, expiresAt, 'expiresAt');
  }

  function _assertHold(
    EquityMultiplierAdapter a,
    uint256 at,
    uint256 releaseAfter,
    uint256 k,
    int256 heldShare
  ) internal view {
    (uint64 at_, uint64 releaseAfter_, uint256 k_, int256 heldShare_) = a.getHold();
    assertEq(at_, at, 'at');
    assertEq(releaseAfter_, releaseAfter, 'releaseAfter');
    assertEq(k_, k, 'k');
    assertEq(heldShare_, heldShare, 'heldShare');
  }
}
// forge-lint: disable-end(unsafe-typecast)
