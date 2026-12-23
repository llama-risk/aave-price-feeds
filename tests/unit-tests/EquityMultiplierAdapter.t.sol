// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import {Test, Vm} from 'forge-std/Test.sol';
import {IAccessManaged} from 'aave-v4/dependencies/openzeppelin/IAccessManaged.sol';

import {EquityMultiplierAdapter} from '../../src/contracts/misc-adapters/EquityMultiplierAdapter.sol';
import {IEquityMultiplierAdapter} from '../../src/interfaces/IEquityMultiplierAdapter.sol';
import {RoundAggregatorMock} from './mocks/RoundAggregatorMock.sol';
import {IssuerModuleMock} from './mocks/IssuerModuleMock.sol';
import {AccessManagerMock} from './mocks/AccessManagerMock.sol';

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
    feed.setLatestAnswer(SHARE);
    module = new IssuerModuleMock(WAD);
    manager = new AccessManagerMock();

    bytes4[6] memory selectors = [
      IEquityMultiplierAdapter.openGate.selector,
      IEquityMultiplierAdapter.closeGate.selector,
      IEquityMultiplierAdapter.scheduleHold.selector,
      IEquityMultiplierAdapter.hold.selector,
      IEquityMultiplierAdapter.cancelHold.selector,
      IEquityMultiplierAdapter.overrideRelease.selector
    ];
    for (uint256 i; i < selectors.length; ++i) {
      manager.setAllowed(council, selectors[i], true);
      if (i < 4) manager.setAllowed(agent, selectors[i], true);
    }
    adapter = _deploy(MAX_STEP);
  }

  function test_constructor() public {
    vm.expectEmit();
    emit IEquityMultiplierAdapter.AcceptedUpdated(0, WAD);
    EquityMultiplierAdapter a = _deploy(MAX_STEP);

    assertEq(address(a.SHARE_FEED()), address(feed));
    assertEq(address(a.ISSUER_MODULE()), address(module));
    assertEq(a.issuerModule(), address(module));
    assertEq(a.TOKEN(), token);
    assertEq(a.MAX_STEP(), MAX_STEP);
    assertEq(a.authority(), address(manager));
    assertEq(a.decimals(), 8);
    assertEq(a.description(), 'TEST / USD');
    assertEq(a.storedAccepted(), WAD);
    assertEq(a.latestAnswer(), SHARE);
  }

  function test_constructor_reverts() public {
    for (uint256 i; i < 4; ++i) {
      IEquityMultiplierAdapter.EquityMultiplierAdapterParams memory p = _params(MAX_STEP);
      if (i == 0) p.authority = address(0);
      if (i == 1) p.shareFeed = address(0);
      if (i == 2) p.issuerModule = address(0);
      if (i == 3) p.token = address(0);
      vm.expectRevert(IEquityMultiplierAdapter.ZeroAddress.selector);
      new EquityMultiplierAdapter(p);
    }
    vm.expectRevert(IEquityMultiplierAdapter.InvalidGate.selector);
    _deploy(0.01e18 + 1);

    module.setMultiplier(0);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidMultiplier.selector);
    _deploy(MAX_STEP);

    module.setMultiplier(WAD);
    module.setFlagged(true);
    vm.expectRevert(IEquityMultiplierAdapter.IssuerFlagged.selector);
    _deploy(MAX_STEP);

    module.setFlagged(false);
    feed.setLatestAnswer(0);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidSharePrice.selector);
    _deploy(MAX_STEP);
  }

  function test_latestAnswer_failures() public {
    _openGate();
    module.setMultiplier(1.005e18);
    module.setReverts(true);
    assertEq(adapter.latestAnswer(), SHARE);
    module.setReverts(false);
    module.setMultiplier(0);
    assertEq(adapter.latestAnswer(), SHARE);

    module.setMultiplier(0.5e18);
    feed.setLatestAnswer(1);
    EquityMultiplierAdapter tiny = _deploy(MAX_STEP);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidSharePrice.selector);
    tiny.latestAnswer();
    feed.setLatestAnswer(-1);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidSharePrice.selector);
    adapter.latestAnswer();
    feed.setReverts(true);
    vm.expectRevert('FEED_REVERTS');
    adapter.latestAnswer();
  }

  function test_accessControl() public {
    uint64 at = uint64(block.timestamp + 1 days);
    _expectUnauthorized(stranger);
    adapter.openGate(MAX_STEP, at);
    _expectUnauthorized(stranger);
    adapter.scheduleHold(at, at, WAD);
    address[2] memory callers = [stranger, agent];
    for (uint256 i; i < callers.length; ++i) {
      _expectUnauthorized(callers[i]);
      adapter.cancelHold();
      _expectUnauthorized(callers[i]);
      adapter.overrideRelease();
    }
  }

  function test_openGate() public {
    uint64 expiresAt = uint64(block.timestamp + 7 days);
    vm.startPrank(agent);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidGate.selector);
    adapter.openGate(0, expiresAt);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidGate.selector);
    adapter.openGate(MAX_STEP + 1, expiresAt);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidGate.selector);
    adapter.openGate(MAX_STEP, uint64(block.timestamp));
    vm.expectRevert(IEquityMultiplierAdapter.InvalidGate.selector);
    adapter.openGate(MAX_STEP, expiresAt + 1);

    vm.expectEmit(address(adapter));
    emit IEquityMultiplierAdapter.GateOpened(MAX_STEP, expiresAt);
    adapter.openGate(MAX_STEP, expiresAt);
    _assertGate(MAX_STEP, T0, expiresAt);

    vm.expectRevert(IEquityMultiplierAdapter.GateAlreadyOpen.selector);
    adapter.openGate(MAX_STEP, expiresAt);
    vm.stopPrank();
  }

  function test_openGate_twentyDayGapExceptCouncil() public {
    _openGate();
    vm.prank(agent);
    adapter.closeGate();
    vm.warp(T0 + 20 days - 1);
    vm.prank(agent);
    vm.expectRevert(IEquityMultiplierAdapter.GateTooSoon.selector);
    adapter.openGate(MAX_STEP, uint64(block.timestamp + 1 days));
    vm.startPrank(council);
    adapter.openGate(MAX_STEP, uint64(block.timestamp + 1 days));
    adapter.closeGate();
    vm.stopPrank();
    vm.warp(block.timestamp + 20 days);
    _openGate();
    _assertGate(MAX_STEP, block.timestamp, block.timestamp + 1 days);
  }

  function test_gate_acceptsOnlyWithinStep() public {
    module.setMultiplier(1.005e18);
    assertEq(adapter.accepted(), WAD);

    _openGate();
    assertEq(adapter.accepted(), 1.005e18);
    module.setMultiplier(1.01e18);
    assertEq(adapter.accepted(), 1.01e18);
    assertEq(adapter.latestAnswer(), (SHARE * 101) / 100);

    module.setMultiplier(1.01e18 + 1);
    assertEq(adapter.accepted(), WAD);
    assertEq(adapter.latestAnswer(), SHARE);
    module.setMultiplier(WAD - 1);
    assertEq(adapter.accepted(), WAD);

    module.setMultiplier(1.005e18);
    module.setFlagged(true);
    assertEq(adapter.accepted(), WAD);
    assertEq(adapter.storedAccepted(), WAD);
  }

  function test_gate_pricesMUntilClosed() public {
    _openGate();
    module.setMultiplier(1.005e18);
    vm.warp(block.timestamp + 30 days);
    assertEq(adapter.accepted(), 1.005e18);
    assertEq(adapter.latestAnswer(), (SHARE * 1005) / 1000);
    adapter.closeGate();
    assertEq(adapter.storedAccepted(), 1.005e18);
    assertEq(adapter.latestAnswer(), (SHARE * 1005) / 1000);
  }

  function test_gateWhileHoldScheduled() public {
    _openGate();
    uint256 at = _scheduleHold(8e18);
    vm.startPrank(council);
    adapter.closeGate();
    adapter.openGate(MAX_STEP, uint64(block.timestamp + 1 days));

    vm.warp(at);
    vm.expectRevert(IEquityMultiplierAdapter.HoldInForce.selector);
    adapter.closeGate();
    adapter.cancelHold();
    adapter.closeGate();
    adapter.scheduleHold(uint64(block.timestamp), uint64(block.timestamp), WAD);
    vm.expectRevert(IEquityMultiplierAdapter.HoldInForce.selector);
    adapter.openGate(MAX_STEP, uint64(block.timestamp + 1 days));
    vm.stopPrank();
  }

  function test_gateOutlastsHold_releaseTakesDividend() public {
    uint256 at = _scheduleHold(8e18);
    vm.prank(agent);
    adapter.openGate(0.005e18, uint64(block.timestamp + 1 days));
    vm.warp(at + 8 hours);
    // expired, but closing it now would drop the dividend
    vm.expectRevert(IEquityMultiplierAdapter.HoldInForce.selector);
    adapter.closeGate();

    feed.setLatestAnswer(SHARE / 8);
    module.setMultiplier(8.04e18 + 1);
    vm.expectPartialRevert(IEquityMultiplierAdapter.MultiplierMismatch.selector);
    adapter.release();
    module.setMultiplier(8.04e18);
    adapter.release();
    assertEq(adapter.storedAccepted(), 8.04e18);
    _assertGate(0, T0, 0);
  }

  function test_release_unscheduledHoldKeepsA() public {
    module.setFlagged(true);
    vm.prank(agent);
    adapter.hold();
    module.setFlagged(false);

    // no gate: a flag cycle can't move A
    module.setMultiplier(WAD + 1);
    vm.expectPartialRevert(IEquityMultiplierAdapter.MultiplierMismatch.selector);
    adapter.release();
    module.setMultiplier(WAD);
    adapter.release();
    assertEq(adapter.storedAccepted(), WAD);
    _assertHolding(false);
  }

  function test_release_smallSplitNeedsCouncil() public {
    uint256[4] memory small = [uint256(1.1e18), 1.25e18, 0.75e18, 1.3e18 - 1];
    for (uint256 i; i < small.length; ++i) {
      _splitReady(small[i]);
      vm.expectRevert(IEquityMultiplierAdapter.SplitNeedsCouncil.selector);
      adapter.release();
      vm.prank(council);
      adapter.overrideRelease();
      assertEq(adapter.storedAccepted(), small[i]);
      _resetA();
    }
    uint256[2] memory edges = [uint256(1.3e18), 0.7e18];
    for (uint256 i; i < edges.length; ++i) {
      _splitReady(edges[i]);
      adapter.release();
      assertEq(adapter.storedAccepted(), edges[i]);
      _resetA();
    }
  }

  function test_checks_matchActions() public {
    vm.startPrank(agent);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidGate.selector);
    adapter.checkOpenGate(0, uint64(block.timestamp + 1 days));
    adapter.checkOpenGate(MAX_STEP, uint64(block.timestamp + 1 days));
    vm.expectRevert(IEquityMultiplierAdapter.NoGate.selector);
    adapter.checkCloseGate();
    vm.expectRevert(IEquityMultiplierAdapter.InvalidHold.selector);
    adapter.checkScheduleHold(uint64(block.timestamp), uint64(block.timestamp), WAD);
    vm.expectRevert(IEquityMultiplierAdapter.HoldNotTriggered.selector);
    adapter.checkHold();
    vm.stopPrank();
    // the Council may schedule without notice
    vm.prank(council);
    adapter.checkScheduleHold(uint64(block.timestamp), uint64(block.timestamp), WAD);

    uint256 at = _scheduleHold(8e18);
    vm.expectRevert(IEquityMultiplierAdapter.TooEarly.selector);
    adapter.checkSnapshotHold();
    vm.expectRevert(IEquityMultiplierAdapter.TooEarly.selector);
    adapter.checkRelease();

    feed.pushRound(245e8, at);
    vm.warp(at + 8 hours);
    assertEq(adapter.checkSnapshotHold(), 245e8);
    module.setMultiplier(8e18);
    feed.setLatestAnswer(245e8 / 8);
    assertEq(adapter.checkRelease(), 8e18);
    adapter.release();
    assertEq(adapter.storedAccepted(), 8e18);
  }

  function test_holdInsideGate_releasesWithDividend() public {
    _openGate();
    module.setFlagged(true);
    vm.prank(agent);
    adapter.hold();
    module.setFlagged(false);
    module.setMultiplier(1.005e18);
    assertEq(adapter.accepted(), WAD);
    assertEq(adapter.latestAnswer(), SHARE);
    adapter.release();
    assertEq(adapter.storedAccepted(), 1.005e18);
    _assertHolding(false);
    _assertGate(0, T0, 0);
  }

  function test_closeGate() public {
    vm.prank(agent);
    vm.expectRevert(IEquityMultiplierAdapter.NoGate.selector);
    adapter.closeGate();

    _openGate();
    module.setMultiplier(1.02e18);
    vm.prank(agent);
    adapter.closeGate();
    assertEq(adapter.storedAccepted(), WAD);

    vm.prank(council);
    adapter.openGate(MAX_STEP, uint64(block.timestamp + 1 days));
    module.setMultiplier(1.005e18);
    _expectUnauthorized(stranger);
    adapter.closeGate();

    vm.warp(block.timestamp + 1 days);
    assertEq(adapter.accepted(), 1.005e18);
    vm.expectEmit(address(adapter));
    emit IEquityMultiplierAdapter.AcceptedUpdated(WAD, 1.005e18);
    vm.expectEmit(address(adapter));
    emit IEquityMultiplierAdapter.GateClosed(1.005e18);
    vm.prank(stranger);
    adapter.closeGate();
    assertEq(adapter.storedAccepted(), 1.005e18);
    assertEq(adapter.latestAnswer(), (SHARE * 1005) / 1000);
    _assertGate(0, T0, 0);
  }

  function test_gateClosed_onCloseGate() public {
    _openGate();
    module.setMultiplier(1.005e18);
    vm.recordLogs();
    vm.prank(agent);
    adapter.closeGate();
    _assertGateClosed(1, 1.005e18);
  }

  function test_gateClosed_onReleaseWithOpenGate() public {
    _openGate();
    module.setFlagged(true);
    vm.prank(agent);
    adapter.hold();
    module.setFlagged(false);
    module.setMultiplier(1.005e18);
    vm.recordLogs();
    adapter.release();
    _assertGateClosed(1, 1.005e18);
    _assertGate(0, T0, 0);

    vm.prank(agent);
    vm.expectRevert(IEquityMultiplierAdapter.NoGate.selector);
    adapter.closeGate();
  }

  function test_gateClosed_notOnReleaseWithoutGate() public {
    _splitReady(8e18);
    vm.recordLogs();
    adapter.release();
    _assertGateClosed(0, 0);
  }

  function test_gateClosed_notOnReleaseAfterGateClosed() public {
    _openGate();
    vm.prank(agent);
    adapter.closeGate();
    _splitReady(8e18);
    vm.recordLogs();
    adapter.release();
    _assertGateClosed(0, 0);
  }

  function test_gateClosed_onOverrideReleaseWithOpenGate() public {
    _openGate();
    module.setMultiplier(8e18);
    vm.recordLogs();
    vm.prank(council);
    adapter.overrideRelease();
    _assertGateClosed(1, 8e18);
    _assertGate(0, T0, 0);
  }

  function test_gateClosed_onOverrideReleaseWithGateAndHold() public {
    _openGate();
    module.setFlagged(true);
    module.setMultiplier(8e18);
    vm.prank(agent);
    adapter.hold();
    vm.recordLogs();
    vm.prank(council);
    adapter.overrideRelease();
    _assertGateClosed(1, 8e18);
    _assertGate(0, T0, 0);
  }

  function test_gateClosed_notOnOverrideReleaseWithoutGate() public {
    _splitReady(8e18);
    vm.recordLogs();
    vm.prank(council);
    adapter.overrideRelease();
    _assertGateClosed(0, 0);
  }

  function test_gateClosed_notOnCancelHold() public {
    _openGate();
    module.setFlagged(true);
    vm.prank(agent);
    adapter.hold();
    vm.recordLogs();
    vm.prank(council);
    adapter.cancelHold();
    _assertGateClosed(0, 0);
    _assertGate(MAX_STEP, T0, T0 + 1 days);
  }

  function test_fuzz_acceptedBoundedByStep(uint256 a, uint256 m, uint256 step) public {
    a = bound(a, 1, 1e30);
    m = bound(m, 0, 2e30);
    step = bound(step, 1, MAX_STEP);
    module.setMultiplier(a);
    adapter = _deploy(MAX_STEP);
    vm.prank(agent);
    adapter.openGate(step, uint64(block.timestamp + 1 days));
    module.setMultiplier(m);
    uint256 accepted = adapter.accepted();
    assertTrue(accepted == a || accepted == m);
    assertGe(accepted, a);
    assertLe(accepted, a + (a * step) / WAD);
  }

  function test_scheduleHold() public {
    uint64 now_ = uint64(block.timestamp);
    vm.startPrank(council);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidHold.selector);
    adapter.scheduleHold(now_ - 1, now_, WAD);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidHold.selector);
    adapter.scheduleHold(now_ + 1, now_, WAD);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidHold.selector);
    adapter.scheduleHold(now_, now_ + 4 days + 1, WAD);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidHold.selector);
    adapter.scheduleHold(now_, now_, 0);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidHold.selector);
    adapter.scheduleHold(now_ + 3 days + 1, now_ + 3 days + 1, WAD);
    vm.stopPrank();

    uint64 at = now_ + 24 hours;
    vm.startPrank(agent);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidHold.selector);
    adapter.scheduleHold(at - 1, at - 1, WAD);
    vm.expectEmit(address(adapter));
    emit IEquityMultiplierAdapter.HoldScheduled(at, at + 4 days, 8e18);
    adapter.scheduleHold(at, at + 4 days, 8e18);
    vm.stopPrank();
    _assertHold(at, at + 4 days, 8e18, 0);
    _assertHolding(false);

    vm.startPrank(council);
    vm.expectRevert(IEquityMultiplierAdapter.HoldAlreadyScheduled.selector);
    adapter.scheduleHold(now_, now_, WAD);
    adapter.cancelHold();
    adapter.scheduleHold(now_, now_, WAD);
    vm.stopPrank();
    _assertHolding(true);
  }

  function test_heldPrice() public {
    vm.expectRevert(IEquityMultiplierAdapter.NoHold.selector);
    adapter.snapshotHold();
    uint256 at = _scheduleHold(8e18);
    vm.expectRevert(IEquityMultiplierAdapter.TooEarly.selector);
    adapter.snapshotHold();

    feed.pushRound(245e8, at);
    feed.pushRound(30e8, at + 1);
    vm.warp(at + 1 hours);
    module.setMultiplier(8e18);
    _assertHolding(true);
    assertEq(adapter.latestAnswer(), 245e8);

    vm.expectEmit(address(adapter));
    emit IEquityMultiplierAdapter.HoldSnapshotted(245e8);
    vm.prank(stranger);
    adapter.snapshotHold();
    _assertHold(at, at + 8 hours, 8e18, 245e8);

    feed.setReverts(true);
    assertEq(adapter.latestAnswer(), 245e8);
    vm.expectRevert(IEquityMultiplierAdapter.AlreadySnapshotted.selector);
    adapter.snapshotHold();
  }

  function test_heldPrice_manyRoundsLate() public {
    uint256 at = _scheduleHold(8e18);
    feed.pushRound(245e8, at);
    for (uint256 i = 1; i <= 5000; ++i) feed.pushRound(30e8, at + i);
    vm.warp(at + 2 days);
    assertEq(adapter.latestAnswer(), 245e8);

    vm.prank(stranger);
    adapter.snapshotHold();
    _assertHold(at, at + 8 hours, 8e18, 245e8);
  }

  function test_heldPrice_newPhase() public {
    uint256 at = _scheduleHold(8e18);
    feed.setPhase(2);
    feed.pushRound(30e8, at + 1);
    vm.warp(at + 1 hours);
    vm.expectRevert(IEquityMultiplierAdapter.HeldShareUnavailable.selector);
    adapter.latestAnswer();
  }

  function test_fuzz_heldShareIsLastRoundAtStart(uint256 before, uint256 afterStart) public {
    before = bound(before, 0, 300);
    afterStart = bound(afterStart, 1, 300);
    uint256 at = _scheduleHold(8e18);
    // round i before the start answers 100e8 + i, the last one lands exactly on the start
    for (uint256 i = 1; i <= before; ++i) feed.pushRound(int256(100e8 + i), at - before + i);
    for (uint256 i = 1; i <= afterStart; ++i) feed.pushRound(30e8, at + i);
    vm.warp(at + afterStart + 1);
    uint256 expected = before == 0 ? uint256(SHARE) : 100e8 + before;
    assertEq(uint256(adapter.latestAnswer()), expected);
  }

  function test_heldPrice_badRounds() public {
    uint256 at = _scheduleHold(8e18);
    feed.pushRound(0, at);
    feed.pushRound(30e8, at + 1);
    vm.warp(at + 1 hours);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidSharePrice.selector);
    adapter.latestAnswer();

    feed.pushRound(30e8, 0);
    feed.pushRound(30e8, at + 2);
    vm.expectRevert(IEquityMultiplierAdapter.HeldShareUnavailable.selector);
    adapter.latestAnswer();

    vm.mockCallRevert(address(feed), abi.encodeWithSelector(feed.getRoundData.selector), '');
    vm.expectRevert(IEquityMultiplierAdapter.HeldShareUnavailable.selector);
    adapter.latestAnswer();
  }

  function test_hold() public {
    module.setFlagged(true);
    _expectUnauthorized(stranger);
    adapter.hold();
    module.setFlagged(false);

    vm.expectRevert(IEquityMultiplierAdapter.HoldNotTriggered.selector);
    vm.prank(agent);
    adapter.hold();
    module.setFlagged(true);
    module.setReverts(true);
    vm.expectRevert(IEquityMultiplierAdapter.HoldNotTriggered.selector);
    vm.prank(agent);
    adapter.hold();

    module.setReverts(false);
    vm.expectEmit(address(adapter));
    emit IEquityMultiplierAdapter.HoldSnapshotted(uint256(SHARE));
    vm.prank(agent);
    adapter.hold();
    _assertHold(T0, T0, WAD, uint256(SHARE));
    _assertHolding(true);

    feed.setLatestAnswer(30e8);
    assertEq(adapter.latestAnswer(), SHARE);
    vm.expectRevert(IEquityMultiplierAdapter.HoldAlreadyScheduled.selector);
    vm.prank(agent);
    adapter.hold();
  }

  function test_checkHold_revertsWhenShareFeedFails() public {
    module.setFlagged(true);
    adapter.checkHold();

    feed.setLatestAnswer(0);
    vm.expectRevert(IEquityMultiplierAdapter.InvalidSharePrice.selector);
    adapter.checkHold();

    feed.setLatestAnswer(SHARE);
    vm.mockCallRevert(address(feed), abi.encodeWithSelector(feed.latestAnswer.selector), '');
    vm.expectRevert();
    adapter.checkHold();
  }

  function test_release_forwardSplit() public {
    _splitReady(8e18);
    vm.expectEmit(address(adapter));
    emit IEquityMultiplierAdapter.HoldReleased(8e18);
    vm.prank(stranger);
    adapter.release();
    assertEq(adapter.storedAccepted(), 8e18);
    assertEq(adapter.latestAnswer(), SHARE);
    _assertHolding(false);
  }

  function test_nextHoldKeepsReleasedUntilItStarts() public {
    _splitReady(8e18);
    adapter.release();
    uint256 at = _scheduleHold(2e18);
    _assertHolding(false);
    vm.warp(at);
    _assertHolding(true);
    vm.prank(council);
    adapter.cancelHold();
    _assertHolding(false);
  }

  function test_release_reverseSplit() public {
    _splitReady(0.1e18);
    adapter.release();
    assertEq(adapter.storedAccepted(), 0.1e18);
    assertEq(adapter.latestAnswer(), SHARE);
  }

  function test_release_reverts() public {
    vm.expectRevert(IEquityMultiplierAdapter.NoHold.selector);
    adapter.release();

    uint256 at = _scheduleHold(8e18);
    vm.warp(at + 8 hours - 1);
    vm.expectRevert(IEquityMultiplierAdapter.TooEarly.selector);
    adapter.release();

    vm.warp(at + 8 hours);
    module.setReverts(true);
    vm.expectRevert(IEquityMultiplierAdapter.IssuerUnreadable.selector);
    adapter.release();

    module.setReverts(false);
    module.setMultiplier(8e18);
    module.setFlagged(true);
    vm.expectRevert(IEquityMultiplierAdapter.IssuerFlagged.selector);
    adapter.release();

    module.setFlagged(false);
    feed.setLatestAnswer((SHARE * 1151) / 8000); // 15.1% above the held price
    vm.expectPartialRevert(IEquityMultiplierAdapter.PriceOutsideBand.selector);
    adapter.release();

    feed.setLatestAnswer(SHARE / 8);
    module.setMultiplier(8e18 - 8e14 - 1); // just over 1 bp below A × k
    vm.expectPartialRevert(IEquityMultiplierAdapter.MultiplierMismatch.selector);
    adapter.release();

    module.setMultiplier(8e18 + 1); // above A × k with no gate open
    vm.expectPartialRevert(IEquityMultiplierAdapter.MultiplierMismatch.selector);
    adapter.release();

    module.setMultiplier(8e18 - 8e14); // 1 bp below A × k
    adapter.release();
    assertEq(adapter.storedAccepted(), 8e18 - 8e14);
  }

  function test_release_blockedWhileShareNotSplit() public {
    _splitReady(1.3e18); // the smallest split error the band has to stop, smaller k needs the Council
    feed.setLatestAnswer(SHARE);
    vm.expectRevert(
      abi.encodeWithSelector(
        IEquityMultiplierAdapter.PriceOutsideBand.selector,
        (uint256(SHARE) * 13) / 10,
        uint256(SHARE)
      )
    );
    adapter.release();
    assertEq(adapter.latestAnswer(), SHARE);
    _assertHolding(true);

    feed.setLatestAnswer((SHARE * 10) / 13);
    adapter.release();
    assertEq(adapter.storedAccepted(), 1.3e18);
    assertApproxEqAbs(adapter.latestAnswer(), SHARE, 1);
  }

  function test_release_fallOutsideBandWaitsForCouncil() public {
    _splitReady(8e18);
    int256 fallen = (SHARE * 849) / 8000; // 15.1% below the held price
    feed.setLatestAnswer(fallen);
    vm.expectPartialRevert(IEquityMultiplierAdapter.PriceOutsideBand.selector);
    adapter.release();
    assertEq(adapter.latestAnswer(), SHARE);

    vm.prank(council);
    adapter.overrideRelease();
    assertEq(adapter.storedAccepted(), 8e18);
    assertEq(adapter.latestAnswer(), fallen * 8);
    _assertHolding(false);
  }

  function test_fuzz_releaseAcrossK(uint256 k, int256 noiseBps) public {
    k = bound(k, WAD / 50, 50 * WAD);
    vm.assume(k <= 0.7e18 || k >= 1.3e18);
    noiseBps = bound(noiseBps, -1490, 1490);
    _splitReady(k);
    feed.setLatestAnswer((SHARE * int256(WAD) * (10_000 + noiseBps)) / (int256(k) * 10_000));
    adapter.release();
    assertEq(adapter.storedAccepted(), k);
  }

  function test_hold_onUnexplainedMultiplier() public {
    module.setMultiplier(WAD + (WAD * MAX_STEP) / WAD); // a dividend inside the step
    vm.expectRevert(IEquityMultiplierAdapter.HoldNotTriggered.selector);
    vm.prank(agent);
    adapter.hold();

    module.setMultiplier(8e18); // an unannounced split
    vm.prank(agent);
    adapter.hold();
    _assertHold(T0, T0, WAD, uint256(SHARE));
    feed.setLatestAnswer(SHARE / 8);
    assertEq(adapter.latestAnswer(), SHARE);

    vm.prank(council);
    adapter.cancelHold();
    module.setMultiplier(0.1e18); // an unannounced reverse split
    vm.prank(agent);
    adapter.hold();
    _assertHolding(true);
  }

  function test_hold_startsScheduledHoldEarly() public {
    uint256 at = _scheduleHold(8e18);
    module.setFlagged(true);
    vm.prank(agent);
    adapter.hold();
    _assertHold(T0, at + 8 hours, 8e18, uint256(SHARE));

    vm.warp(at + 8 hours);
    module.setFlagged(false);
    module.setMultiplier(8e18);
    feed.setLatestAnswer(SHARE / 8);
    adapter.release();
    assertEq(adapter.storedAccepted(), 8e18);
  }

  function test_hold_staysUntilEnded() public {
    uint256 at = _scheduleHold(8e18);
    vm.warp(at + 30 days);
    module.setMultiplier(8e18);
    feed.setLatestAnswer(SHARE / 8);
    _assertHolding(true);
    assertEq(adapter.latestAnswer(), SHARE);
    adapter.release();
    assertEq(adapter.storedAccepted(), 8e18);
    _assertHolding(false);
  }

  function test_cancelHold() public {
    vm.prank(council);
    vm.expectRevert(IEquityMultiplierAdapter.NoHold.selector);
    adapter.cancelHold();
    vm.warp(_scheduleHold(8e18) + 1 hours);
    module.setMultiplier(8e18);
    vm.expectEmit(address(adapter));
    emit IEquityMultiplierAdapter.HoldCancelled();
    vm.prank(council);
    adapter.cancelHold();
    assertEq(adapter.storedAccepted(), WAD);
    _assertHold(0, 0, 0, 0);
    _assertHolding(false);
  }

  function test_overrideRelease() public {
    _openGate();
    module.setFlagged(true);
    module.setMultiplier(8e18);
    vm.prank(agent);
    adapter.hold();

    module.setReverts(true);
    vm.prank(council);
    vm.expectRevert(IEquityMultiplierAdapter.IssuerUnreadable.selector);
    adapter.overrideRelease();

    module.setReverts(false);
    vm.prank(council);
    adapter.overrideRelease();
    assertEq(adapter.storedAccepted(), 8e18);
    assertEq(adapter.latestAnswer(), SHARE * 8);
    _assertHolding(false);
    _assertGate(0, T0, 0);
  }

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

  function _openGate() internal {
    vm.prank(agent);
    adapter.openGate(MAX_STEP, uint64(block.timestamp + 1 days));
  }

  function _scheduleHold(uint256 k) internal returns (uint256 at) {
    at = block.timestamp + 1 days;
    vm.prank(agent);
    adapter.scheduleHold(uint64(at), uint64(at + 8 hours), k);
  }

  /// @dev Back to A = 1 with the share price at SHARE
  function _resetA() internal {
    module.setMultiplier(WAD);
    feed.setLatestAnswer(SHARE);
    vm.prank(council);
    adapter.overrideRelease();
  }

  /// @dev At the release time with m = A × k and the share price ÷ k
  function _splitReady(uint256 k) internal {
    vm.warp(_scheduleHold(k) + 8 hours);
    module.setMultiplier(k);
    feed.setLatestAnswer(int256((uint256(SHARE) * WAD) / k));
  }

  function _expectUnauthorized(address caller) internal {
    vm.prank(caller);
    vm.expectRevert(
      abi.encodeWithSelector(IAccessManaged.AccessManagedUnauthorized.selector, caller)
    );
  }

  /// @dev GateClosed events since vm.recordLogs
  function _assertGateClosed(uint256 count, uint256 accepted) internal view {
    Vm.Log[] memory logs = vm.getRecordedLogs();
    uint256 found;
    for (uint256 i; i < logs.length; ++i) {
      if (logs[i].topics[0] != IEquityMultiplierAdapter.GateClosed.selector) continue;
      ++found;
      assertEq(logs[i].emitter, address(adapter));
      assertEq(abi.decode(logs[i].data, (uint256)), accepted);
    }
    assertEq(found, count, 'GateClosed count');
  }

  function _assertGate(uint256 step, uint256 openedAt, uint256 expiresAt) internal view {
    (uint256 s, uint256 o, uint256 e) = adapter.gate();
    assertEq(abi.encode(s, o, e), abi.encode(step, openedAt, expiresAt));
  }

  function _assertHold(
    uint256 at,
    uint256 releaseAfter,
    uint256 k,
    uint256 heldShare
  ) internal view {
    (uint256 a, uint256 r, uint256 k_, uint256 h) = adapter.scheduledHold();
    assertEq(abi.encode(a, r, k_, h), abi.encode(at, releaseAfter, k, heldShare));
  }

  function _assertHolding(bool holding) internal view {
    assertEq(adapter.holding(), holding, 'holding');
  }
}
// forge-lint: disable-end(unsafe-typecast)
