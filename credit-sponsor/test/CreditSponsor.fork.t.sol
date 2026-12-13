// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {CreditSponsor} from "../src/CreditSponsor.sol";
import {PaymentContext, Call} from "../src/ISponsor.sol";

interface IRegistryView {
    function lockedBalanceOf(address) external view returns (uint256);
    function maxGasPriceOf(address) external view returns (uint256);
    function withdrawalOf(address) external view returns (uint256 amount, uint256 readyBlock);
    function getWithdrawDelayBlocks() external view returns (uint256);
}

interface IV1 {
    function owner() external view returns (address);
    function withdrawVault(uint256 amount) external;
    function claimVault() external;
    function sweep(address payable to) external;
}

/// Runs against a local fork of Atlantic with the real SponsorRegistry:
///   forge test --match-contract Fork --fork-url https://atlantic.dplabs-internal.com
/// The 0x53 envelope itself cannot be sent on a local fork, so the node's role is played by
/// pranking the sender into willPay, exactly as the node calls it.
contract CreditSponsorForkTest is Test {
    address constant REGISTRY = 0x6971878D08a820dCd2ac83a879752788aDE4F6C5;
    address constant APP = 0x8C8bd92385A2945b1C9Dc3e6E33b4b24E09c0983;
    IRegistryView reg = IRegistryView(REGISTRY);
    CreditSponsor s;
    address user = makeAddr("user");

    uint64 constant GAS = 200_000;
    uint256 constant FEE = 2 gwei;
    uint96 constant UNIT = uint96(GAS * FEE);

    function setUp() public {
        if (block.chainid != 688689) vm.skip(true); // only meaningful on an Atlantic fork
        s = new CreditSponsor(REGISTRY, GAS, 3 * UNIT, UNIT, 10 * UNIT, 1);
        s.setTarget(APP, true);
        s.enroll(user, true);
    }

    function willPay(address sender) internal returns (bool) {
        Call[] memory calls = new Call[](1);
        calls[0] = Call(APP, 0, abi.encodeWithSignature("run(uint256)", 1));
        vm.prank(sender);
        return s.willPay(PaymentContext(688689, sender, 0, GAS, FEE, 0, calls, ""));
    }

    function test_fork_registryAcceptsSponsor_andFullLifecycle() public {
        // Real registry: price cap keyed by the sponsor, ERC-165 probes run on lock.
        s.setRegistryMaxGasPrice(FEE);
        assertEq(reg.maxGasPriceOf(address(s)), FEE);
        s.fundAndLock{value: 50 ether}();
        assertEq(reg.lockedBalanceOf(address(s)), 50 ether);

        // Credit fills, then declines.
        assertTrue(willPay(user));
        assertTrue(willPay(user));
        assertTrue(willPay(user));
        assertFalse(willPay(user));

        // Repay goes straight back into the real vault.
        vm.deal(user, 1 ether);
        vm.prank(user);
        s.repay{value: 3 * UNIT}(user);
        assertEq(reg.lockedBalanceOf(address(s)), 50 ether + uint256(3 * UNIT));
        assertEq(s.creditLimit(user), 4 * UNIT);
        assertTrue(willPay(user));

        // Full exit through the real registry: withdraw, wait the delay, claim, sweep.
        uint256 locked = reg.lockedBalanceOf(address(s));
        s.withdrawVault();
        (uint256 pending, uint256 readyBlock) = reg.withdrawalOf(address(s));
        assertEq(pending, locked);
        vm.roll(readyBlock + 1);
        s.claimVault();
        assertEq(address(s).balance, locked);
        address payable to = payable(makeAddr("treasury")); // fresh address, no live balance on Atlantic
        s.sweep(to);
        assertEq(to.balance, locked);
    }

    /// Dress rehearsal of the v1 -> v2 move against live state: exit the old sponsor's real vault,
    /// hand the PROS over, and check that v2 is funded and sponsoring.
    function test_fork_migrateVaultFromV1() public {
        IV1 v1 = IV1(0x921C48176ea5c231d36a12c2F9402eb44eE6ABaE);
        uint256 locked = reg.lockedBalanceOf(address(v1));
        if (locked == 0) return vm.skip(true); // already migrated
        address payable owner = payable(v1.owner());
        uint256 ownerBefore = owner.balance;

        s.setRegistryMaxGasPrice(FEE);
        s.transferOwnership(owner);
        vm.startPrank(owner);
        s.acceptOwnership();
        v1.withdrawVault(locked);
        (, uint256 readyBlock) = reg.withdrawalOf(address(v1));
        vm.roll(readyBlock + 1);
        v1.claimVault();
        v1.sweep(owner);
        s.fundAndLock{value: locked}();
        vm.stopPrank();

        assertEq(reg.lockedBalanceOf(address(v1)), 0);
        assertEq(reg.lockedBalanceOf(address(s)), locked); // every wei moved
        assertEq(owner.balance, ownerBefore); // nothing left behind with the owner
        assertTrue(willPay(user));
    }

    function test_fork_rejectsNonPayerLockWithoutInterface() public {
        // Control for the ERC-165 probe: a contract without willPay cannot be funded.
        vm.expectRevert();
        (bool ok,) = REGISTRY.call{value: 1 ether}(abi.encodeWithSignature("lockFor(address)", APP));
        ok; // expectRevert asserts the inner revert
    }
}
