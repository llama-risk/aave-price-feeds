// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

// RPC_BASE=<url> forge test --match-contract EquityMultiplierAdapterForkTest -vvv

import {Test} from 'forge-std/Test.sol';
import {IAccessManager} from 'aave-v4/dependencies/openzeppelin/IAccessManager.sol';

import {EquityMultiplierAdapter} from '../../src/contracts/misc-adapters/EquityMultiplierAdapter.sol';
import {CoinbaseB20IssuerModule} from '../../src/contracts/misc-adapters/CoinbaseB20IssuerModule.sol';
import {IEquityMultiplierAdapter} from '../../src/interfaces/IEquityMultiplierAdapter.sol';
import {ShareOnlyFeedWrapper} from '../utils/ShareOnlyFeedWrapper.sol';

interface IAaveV4Oracle {
  function setReserveSource(uint256 reserveId, address source) external;

  function getReservePrice(uint256 reserveId) external view returns (uint256);
}

/**
 * @dev Replays on Base the NVDAc dividend of 1 Oct 2026 and the SNDKc 8-for-1 split of 19–20 Nov 2026.
 * B20 tokens are a Base precompile the local EVM cannot run: at every block the token getters the
 * registry and the module read are mirrored from the RPC with vm.mockCall. Chainlink has no
 * share-only feed on Base yet, so the share feed is the Coinbase feed ÷ the registry's m.
 */
contract EquityMultiplierAdapterForkTest is Test {
  address public constant REGISTRY = 0x3f3E8cf41cdd3b1D118c16471aB0113DfDDd5CaD;
  address public constant MAG7_SPOKE = 0x17905Db0e4A3514467539956c084180616AE7B8D;
  IAaveV4Oracle public constant MAG7_SPOKE_ORACLE =
    IAaveV4Oracle(0xaBaf048fD7675Ea34a84332371ffd5D55E322A47);
  IAccessManager public constant ACCESS_MANAGER =
    IAccessManager(0x4010C94698EDE9d895814502B6EB122D764a1Cc6);
  address public constant ACCESS_MANAGER_ADMIN = 0x187AAE17d4931310B3fc75743e7F16Bdc9eD77e9;

  uint64 public constant AGENT_ROLE = 9101;
  uint64 public constant COUNCIL_ROLE = 9102;

  bytes4 public constant B20_MULTIPLIER = 0x1b3ed722;
  bytes4 public constant B20_NEW_UI_MULTIPLIER = 0xdc767007;
  bytes4 public constant B20_EFFECTIVE_AT = 0x97a4064f;

  // NVDAc
  address public constant NVDA_FEED = 0x04689a41629776563E6822F76f2e57D148d28513;
  address public constant NVDA = 0xb20000000000000000000078ee7ce2fE4908108C;
  uint256 public constant NVDA_RESERVE_ID = 5;
  uint256 public constant NVDA_START = 52011727; // Wed 30 Sep 2026 20:00 ET
  uint256 public constant NVDA_BEFORE = 52041959; // m = 1, round 473
  uint256 public constant NVDA_AFTER = 52041960; // m rises by the dividend
  uint256 public constant NVDA_NEXT_ROUND = 52043616; // round 474
  uint256 public constant NVDA_EXPIRED = 52227727; // Mon 5 Oct 2026 20:00 ET
  uint256 public constant NVDA_M = 1000537939576369481;
  uint256 public constant NVDA_STEP = uint256(65 * 25 * 125 * 1e18) / (22458 * 1e4);
  uint64 public constant NVDA_EXPIRES_AT = 1791244800;

  // SNDKc
  address public constant SNDK_FEED = 0x388b0dC46C0Fb05A74BeE0994fa5b02c6Fcca2eA;
  address public constant SNDK = 0xb200000000000000000000397293Cb8cda9a10c5;
  uint256 public constant SNDK_START = 59280122; // Wed 18 Nov 2026 19:00 ET
  uint256 public constant SNDK_FLAG_SET = 59654861;
  uint256 public constant SNDK_STAGED = 59674150;
  uint256 public constant SNDK_HOLD_START = 59730122; // Thu 20:00 ET
  uint256 public constant SNDK_SPLIT = 59802122; // Fri 00:00 ET, m = 8
  uint256 public constant SNDK_RELEASE_TIME = 59874122; // Fri 04:00 ET, still flagged
  uint256 public constant SNDK_FLAG_LAST = 59973964;
  uint256 public constant SNDK_FLAG_CLEARED = 59973965;
  uint256 public constant SNDK_NEXT_ROUND = 59974056;
  int256 public constant SNDK_HELD = 75984100000; // last round before the freeze
  uint64 public constant SNDK_HOLD_AT = 1795136400;
  uint64 public constant SNDK_RELEASE_AFTER = 1795165200;
  uint64 public constant SNDK_EFFECTIVE_AT = 1795150800;

  address public agent = makeAddr('agent');
  address public council = makeAddr('council');
  address public stranger = makeAddr('stranger');

  address public token;
  CoinbaseB20IssuerModule public module;
  ShareOnlyFeedWrapper public wrapper;
  EquityMultiplierAdapter public adapter;

  // ---------------------------------------------------------------------------
  // NVDAc dividend
  // ---------------------------------------------------------------------------

  function test_nvda_dividendAcceptedInsideGate() public {
    _deployAt(NVDA_START, NVDA_FEED, NVDA, 0.01e18);
    vm.makePersistent(address(MAG7_SPOKE_ORACLE));
    vm.prank(MAG7_SPOKE);
    MAG7_SPOKE_ORACLE.setReserveSource(NVDA_RESERVE_ID, address(adapter));
    vm.prank(agent);
    adapter.openGate(NVDA_STEP, NVDA_EXPIRES_AT);

    _goTo(NVDA_BEFORE);
    assertEq(adapter.accepted(), 1e18);
    assertEq(adapter.latestAnswer(), 23025000000);

    _goTo(NVDA_AFTER);
    assertEq(module.multiplier(NVDA), NVDA_M);
    assertEq(adapter.accepted(), NVDA_M);
    assertEq(adapter.storedAccepted(), 1e18);
    assertApproxEqAbs(adapter.latestAnswer(), 23025000000, 1);
    assertEq(MAG7_SPOKE_ORACLE.getReservePrice(NVDA_RESERVE_ID), uint256(adapter.latestAnswer()));

    _goTo(NVDA_NEXT_ROUND);
    assertApproxEqAbs(adapter.latestAnswer(), 23141942273, 1);

    _goTo(NVDA_EXPIRED);
    assertEq(module.multiplier(NVDA), NVDA_M);
    assertEq(adapter.accepted(), 1e18);
    vm.prank(stranger);
    adapter.closeGate();
    assertEq(adapter.storedAccepted(), NVDA_M);
    assertApproxEqAbs(adapter.latestAnswer(), 24001904632, 1);
    assertEq(MAG7_SPOKE_ORACLE.getReservePrice(NVDA_RESERVE_ID), uint256(adapter.latestAnswer()));
  }

  function test_nvda_riseAboveStepKeptOut() public {
    _deployAt(NVDA_START, NVDA_FEED, NVDA, 0.01e18);
    vm.prank(agent);
    adapter.openGate(NVDA_STEP, NVDA_EXPIRES_AT);

    _goTo(NVDA_AFTER);
    _mockMultiplier(1e18 + NVDA_STEP + 1);
    assertEq(adapter.accepted(), 1e18);

    _goTo(NVDA_EXPIRED);
    _mockMultiplier(1e18 + NVDA_STEP + 1);
    vm.prank(stranger);
    adapter.closeGate();
    assertEq(adapter.storedAccepted(), 1e18);
  }

  function test_nvda_stepBelowRealRiseKeptOut() public {
    _deployAt(NVDA_START, NVDA_FEED, NVDA, 0.01e18);
    vm.prank(agent);
    adapter.openGate(5e14, NVDA_EXPIRES_AT);

    _goTo(NVDA_AFTER);
    assertEq(module.multiplier(NVDA), NVDA_M);
    assertEq(adapter.accepted(), 1e18);

    _goTo(NVDA_EXPIRED);
    vm.prank(stranger);
    adapter.closeGate();
    assertEq(adapter.storedAccepted(), 1e18);
  }

  function test_nvda_noGateKeptOut() public {
    _deployAt(NVDA_START, NVDA_FEED, NVDA, 0.01e18);
    _goTo(NVDA_AFTER);
    assertEq(module.multiplier(NVDA), NVDA_M);
    assertEq(adapter.accepted(), 1e18);
  }

  // ---------------------------------------------------------------------------
  // SNDKc 8-for-1 split
  // ---------------------------------------------------------------------------

  function test_sndk_splitHeldAndReleased() public {
    _deployAt(SNDK_START, SNDK_FEED, SNDK, 0);
    vm.prank(agent);
    adapter.scheduleHold(SNDK_HOLD_AT, SNDK_RELEASE_AFTER, 8e18);

    _goTo(SNDK_FLAG_SET);
    assertTrue(module.flagged(SNDK));
    assertEq(adapter.latestAnswer(), SNDK_HELD);
    _assertHoldStatus(false, false);

    _goTo(SNDK_STAGED);
    (uint256 stagedM, uint64 stagedAt) = module.staged(SNDK);
    assertEq(stagedM, 8e18);
    assertEq(stagedAt, SNDK_EFFECTIVE_AT);

    _goTo(SNDK_HOLD_START);
    _assertHoldStatus(true, false);
    vm.prank(stranger);
    adapter.snapshotHold(0);
    (, , , int256 heldShare) = adapter.getHold();
    assertEq(heldShare, SNDK_HELD);
    assertEq(adapter.latestAnswer(), SNDK_HELD);

    _goTo(SNDK_SPLIT);
    assertEq(module.multiplier(SNDK), 8e18);
    assertEq(adapter.accepted(), 1e18);
    assertEq(adapter.latestAnswer(), SNDK_HELD);
    // what share × A would read without the hold
    assertEq((wrapper.latestAnswer() * 1e18) / int256(adapter.storedAccepted()), 9498012500);
    vm.expectRevert(IEquityMultiplierAdapter.ReleaseTooEarly.selector);
    adapter.release();

    _goTo(SNDK_RELEASE_TIME);
    assertEq(block.timestamp, SNDK_RELEASE_AFTER);
    vm.expectRevert(IEquityMultiplierAdapter.IssuerFlagged.selector);
    adapter.release();

    _goTo(SNDK_FLAG_LAST);
    vm.expectRevert(IEquityMultiplierAdapter.IssuerFlagged.selector);
    adapter.release();

    _goTo(SNDK_FLAG_CLEARED);
    vm.prank(stranger);
    adapter.release();
    assertEq(adapter.storedAccepted(), 8e18);
    _assertHoldStatus(false, true);
    assertEq(adapter.latestAnswer(), SNDK_HELD);

    _goTo(SNDK_NEXT_ROUND);
    assertApproxEqAbs(adapter.latestAnswer(), 70921999992, 8);
  }

  function test_sndk_releaseBlockedOnWrongRatio() public {
    _deployAt(SNDK_START, SNDK_FEED, SNDK, 0);
    vm.prank(agent);
    adapter.scheduleHold(SNDK_HOLD_AT, SNDK_RELEASE_AFTER, 4e18);

    _goTo(SNDK_HOLD_START);
    adapter.snapshotHold(0);

    _goTo(SNDK_FLAG_CLEARED);
    _assertHoldStatus(true, false);
    vm.expectRevert(
      abi.encodeWithSelector(IEquityMultiplierAdapter.MultiplierMismatch.selector, 8e18, 4e18)
    );
    adapter.release();

    vm.prank(council);
    adapter.overrideRelease();
    assertEq(adapter.storedAccepted(), 8e18);
    _assertHoldStatus(false, true);
    assertEq(adapter.latestAnswer(), SNDK_HELD);
  }

  function test_sndk_noHoldMultiplierKeptOut() public {
    _deployAt(SNDK_START, SNDK_FEED, SNDK, 0);
    _goTo(SNDK_SPLIT);
    assertEq(module.multiplier(SNDK), 8e18);
    assertEq(adapter.accepted(), 1e18);
    // without a hold the split m stays out and the price follows the share price
    assertEq(adapter.latestAnswer(), 9498012500);
  }

  function test_sndk_permissionlessHoldThenOverride() public {
    _deployAt(SNDK_START, SNDK_FEED, SNDK, 0);

    _goTo(SNDK_FLAG_SET);
    vm.prank(stranger);
    adapter.hold();
    _assertHoldStatus(true, false);
    (, , uint256 k, int256 heldShare) = adapter.getHold();
    assertEq(k, 1e18);
    assertEq(heldShare, SNDK_HELD);

    _goTo(SNDK_SPLIT);
    assertEq(adapter.accepted(), 1e18);
    assertEq(adapter.latestAnswer(), SNDK_HELD);

    _goTo(SNDK_FLAG_CLEARED);
    vm.expectRevert(
      abi.encodeWithSelector(IEquityMultiplierAdapter.MultiplierMismatch.selector, 8e18, 1e18)
    );
    adapter.release();

    vm.prank(council);
    adapter.overrideRelease();
    assertEq(adapter.storedAccepted(), 8e18);
    _assertHoldStatus(false, true);
    assertEq(adapter.latestAnswer(), SNDK_HELD);
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  function _deployAt(uint256 blockNumber, address feed, address token_, uint256 maxStep) internal {
    vm.createSelectFork(vm.rpcUrl('base'), blockNumber);
    token = token_;
    _mockToken(blockNumber);

    module = new CoinbaseB20IssuerModule(REGISTRY);
    wrapper = new ShareOnlyFeedWrapper(feed, REGISTRY, token_);
    adapter = new EquityMultiplierAdapter(
      IEquityMultiplierAdapter.EquityMultiplierAdapterParams({
        authority: address(ACCESS_MANAGER),
        shareFeed: address(wrapper),
        issuerModule: address(module),
        token: token_,
        maxStep: maxStep,
        description: 'Equity / USD'
      })
    );
    assertEq(adapter.storedAccepted(), 1e18);

    bytes4[] memory agentSelectors = new bytes4[](3);
    agentSelectors[0] = IEquityMultiplierAdapter.openGate.selector;
    agentSelectors[1] = IEquityMultiplierAdapter.closeGate.selector;
    agentSelectors[2] = IEquityMultiplierAdapter.scheduleHold.selector;
    bytes4[] memory councilSelectors = new bytes4[](2);
    councilSelectors[0] = IEquityMultiplierAdapter.cancelHold.selector;
    councilSelectors[1] = IEquityMultiplierAdapter.overrideRelease.selector;

    vm.startPrank(ACCESS_MANAGER_ADMIN);
    ACCESS_MANAGER.setTargetFunctionRole(address(adapter), agentSelectors, AGENT_ROLE);
    ACCESS_MANAGER.setTargetFunctionRole(address(adapter), councilSelectors, COUNCIL_ROLE);
    ACCESS_MANAGER.grantRole(AGENT_ROLE, agent, 0);
    ACCESS_MANAGER.grantRole(AGENT_ROLE, council, 0);
    ACCESS_MANAGER.grantRole(COUNCIL_ROLE, council, 0);
    vm.stopPrank();

    vm.makePersistent(address(adapter), address(module), address(wrapper));
    vm.makePersistent(address(ACCESS_MANAGER));
  }

  function _goTo(uint256 blockNumber) internal {
    vm.rollFork(blockNumber);
    _mockToken(blockNumber);
  }

  /// @dev Mirrors the token getters at `blockNumber`
  function _mockToken(uint256 blockNumber) internal {
    bytes4[3] memory selectors = [B20_MULTIPLIER, B20_NEW_UI_MULTIPLIER, B20_EFFECTIVE_AT];
    for (uint256 i; i < selectors.length; ++i) {
      bytes memory result = vm.rpc(
        'eth_call',
        string.concat(
          '[{"to":"',
          vm.toString(token),
          '","data":"',
          vm.toString(abi.encodePacked(selectors[i])),
          '"},"',
          _hexQuantity(blockNumber),
          '"]'
        )
      );
      vm.mockCall(token, abi.encodePacked(selectors[i]), result);
    }
  }

  function _mockMultiplier(uint256 m) internal {
    vm.mockCall(token, abi.encodePacked(B20_MULTIPLIER), abi.encode(m));
  }

  function _assertHoldStatus(bool holding, bool released) internal view {
    (bool h, bool r) = adapter.holdStatus();
    assertEq(h, holding, 'holding');
    assertEq(r, released, 'released');
  }

  /// @dev JSON-RPC block quantity: hex without leading zeros
  function _hexQuantity(uint256 x) internal pure returns (string memory) {
    if (x == 0) return '0x0';
    bytes16 digits = '0123456789abcdef';
    uint256 len;
    for (uint256 t = x; t != 0; t >>= 4) ++len;
    bytes memory out = new bytes(len + 2);
    out[0] = '0';
    out[1] = 'x';
    for (uint256 i = len + 1; i >= 2; --i) {
      out[i] = digits[x & 0xf];
      x >>= 4;
    }
    return string(out);
  }
}
