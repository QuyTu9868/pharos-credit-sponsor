// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {CreditSponsor} from "../src/CreditSponsor.sol";
import {RewardGame} from "../src/examples/RewardGame.sol";
import {PaymentContext, Call} from "../src/ISponsor.sol";

contract RegistryMock {
    mapping(address => uint256) public lockedBalanceOf;
    mapping(address => uint256) public maxGasPriceOf;

    function lockFor(address payer) external payable {
        require(pending[payer] == 0, "Withdrawal pending");
        lockedBalanceOf[payer] += msg.value;
    }

    function setMaxGasPrice(uint256 p) external {
        maxGasPriceOf[msg.sender] = p;
    }

    mapping(address => uint256) public pending;

    function withdraw(uint256 amount) external {
        require(amount == lockedBalanceOf[msg.sender], "full exit only");
        lockedBalanceOf[msg.sender] = 0;
        pending[msg.sender] = amount;
    }

    function claim() external {
        uint256 amt = pending[msg.sender];
        pending[msg.sender] = 0;
        (bool ok,) = msg.sender.call{value: amt}("");
        require(ok, "claim transfer failed");
    }
}

/// An app that repays for its users and has no receive().
contract NoReceiveApp {
    function payFor(CreditSponsor s, address u) external payable {
        s.repay{value: msg.value}(u);
    }
}

contract CreditSponsorTest is Test {
    RegistryMock reg;
    CreditSponsor s;
    address app = makeAddr("app");
    address a = makeAddr("a"); // not address(0xA): low addresses are precompiles
    address c = makeAddr("c");

    uint64 constant GAS = 100_000;
    uint256 constant FEE = 1 gwei;
    uint96 constant COST = uint96(GAS * FEE); // 0.0001 PROS

    function setUp() public {
        reg = new RegistryMock();
        // maxGas 200k, base line = 3 txs, +1 tx per full line repaid on time, max 5 txs, due 1 epoch later
        s = new CreditSponsor(address(reg), 200_000, 3 * COST, COST, 5 * COST, 1);
        s.setTarget(app, true);
        s.enroll(a, true);
    }

    function test_unenrolledWalletGetsNoCredit() public {
        address fresh = address(0xF00D);
        assertEq(s.creditLimit(fresh), 0);
        assertFalse(pay(fresh)); // throwaway wallet: nothing to drain
        s.enroll(fresh, true);
        assertTrue(pay(fresh));
    }

    function test_onlyOwnerOrEnrollerCanEnroll() public {
        vm.prank(c);
        vm.expectRevert(CreditSponsor.OnlyEnroller.selector);
        s.enroll(c, true);
        s.setEnroller(app, true);
        vm.prank(app);
        s.enroll(c, true);
        assertTrue(s.enrolled(c));
    }

    function test_chargesWorstCaseFromSignedFields() public {
        Call[] memory calls = new Call[](1);
        calls[0] = Call(app, 0, hex"12345678");
        PaymentContext memory p = PaymentContext(688689, a, 0, GAS, 3 * FEE, 0.1 gwei, calls, "");
        vm.prank(a);
        assertTrue(s.willPay(p));
        (uint256 debt,,,) = s.accounts(a);
        assertEq(debt, uint256(GAS) * 3 * FEE); // gasLimit * maxFeePerGas
    }

    function test_willPayIgnoresBlockContext() public {
        // Same input must give the same decision and charge whatever the block looks like.
        uint256 snap = vm.snapshotState();
        assertTrue(pay(a));
        (uint256 d1,,,) = s.accounts(a);
        vm.revertToState(snap);
        vm.warp(block.timestamp + 365 days);
        vm.roll(block.number + 1_000_000);
        vm.fee(500 gwei);
        assertTrue(pay(a));
        (uint256 d2,,,) = s.accounts(a);
        assertEq(d1, d2);
    }

    /// Atlantic runs txs in parallel and serialises those that write the same slot. willPay must
    /// only write the sender's own Account slots, so two users never block each other.
    function test_willPayWritesOnlySenderSlots() public {
        address b = makeAddr("b");
        s.enroll(b, true);
        assertTrue(pay(b)); // b already has debt, so a's writes can't hide behind a fresh slot

        vm.record();
        assertTrue(pay(a));
        (, bytes32[] memory writes) = vm.accesses(address(s));

        bytes32 slot = keccak256(abi.encode(a, uint256(3))); // `accounts` is slot 3 (forge inspect CreditSponsor storageLayout)
        for (uint256 i; i < writes.length; i++) {
            assertEq(writes[i], slot, "willPay wrote a shared slot");
        }
        assertGt(writes.length, 0);
    }

    function test_vaultExitRoundTrip() public {
        s.fundAndLock{value: 1 ether}();
        vm.prank(c);
        vm.expectRevert(CreditSponsor.OnlyOwner.selector);
        s.withdrawVault();
        // Griefing: anyone can lock 1 wei for the sponsor right before the exit. It must still work.
        vm.deal(c, 1);
        vm.prank(c);
        reg.lockFor{value: 1}(address(s));
        s.withdrawVault();
        s.claimVault(); // PROS land in the sponsor via receive()
        assertEq(address(s).balance, 1 ether + 1);
        address payable to = payable(makeAddr("treasury"));
        s.sweep(to);
        assertEq(to.balance, 1 ether + 1);
        assertEq(address(s).balance, 0);
    }

    function ctx(address sender, address to, uint256 value, uint64 gas) internal pure returns (PaymentContext memory p) {
        Call[] memory calls = new Call[](1);
        calls[0] = Call(to, value, hex"12345678");
        p = PaymentContext(688689, sender, 0, gas, FEE, 0, calls, "");
    }

    function pay(address sender) internal returns (bool) {
        vm.prank(sender);
        return s.willPay(ctx(sender, app, 0, GAS));
    }

    function test_chargesDebtAndSetsDueDate() public {
        assertTrue(pay(a));
        (uint256 debt, uint32 dueEpoch,,) = s.accounts(a);
        assertEq(debt, COST);
        assertEq(dueEpoch, s.epoch() + 1);
    }

    function test_rejectsOverCreditLimit() public {
        assertTrue(pay(a));
        assertTrue(pay(a));
        assertTrue(pay(a));
        assertFalse(pay(a)); // 4th tx exceeds 3-tx line
        (uint256 debt,,,) = s.accounts(a);
        assertEq(debt, 3 * COST); // rejection booked nothing
    }

    function test_rejectsSpoofedCaller() public {
        // C calls willPay directly pretending to be A: must not touch A's debt
        vm.prank(c);
        assertFalse(s.willPay(ctx(a, app, 0, GAS)));
        (uint256 debt,,,) = s.accounts(a);
        assertEq(debt, 0);
    }

    function test_rejectsWrongTargetValueAndGas() public {
        vm.startPrank(a);
        assertFalse(s.willPay(ctx(a, address(0xBAD), 0, GAS)));
        assertFalse(s.willPay(ctx(a, app, 1, GAS)));
        assertFalse(s.willPay(ctx(a, app, 0, 300_000)));
        vm.stopPrank();
        (uint256 debt,,,) = s.accounts(a);
        assertEq(debt, 0);
    }

    function test_repayReopensCreditAndGrowsLimit() public {
        for (uint256 i; i < 3; i++) assertTrue(pay(a));
        vm.deal(a, 1 ether);
        vm.prank(a);
        s.repay{value: 3 * COST}(a);
        (uint256 debt,, uint32 onTime,) = s.accounts(a);
        assertEq(debt, 0);
        assertEq(onTime, 1);
        assertEq(s.creditLimit(a), 4 * COST);
        assertEq(reg.lockedBalanceOf(address(s)), 3 * COST); // repayment refilled the vault
        assertTrue(pay(a));
    }

    function test_limitCapped() public {
        vm.deal(a, 1 ether);
        for (uint256 i; i < 20; i++) {
            assertTrue(pay(a));
            vm.prank(a);
            s.repay{value: COST}(a);
            // 3 txs repaid: 3 -> 4. Then 4 more: 4 -> 5. Then capped.
            assertEq(s.creditLimit(a), (i < 2 ? 3 : i < 6 ? 4 : 5) * COST);
        }
    }

    function test_overdueFreezesAndLateRepayResetsScore() public {
        vm.deal(a, 1 ether);
        for (uint256 i; i < 3; i++) assertTrue(pay(a));
        vm.prank(a);
        s.repay{value: 3 * COST}(a); // a full line on time, score 1
        assertEq(s.creditLimit(a), 4 * COST);
        assertTrue(pay(a));
        s.advanceEpoch();
        s.advanceEpoch(); // now past the due epoch
        assertTrue(s.isOverdue(a));
        assertEq(s.availableCredit(a), 0);
        assertFalse(pay(a)); // frozen
        vm.prank(a);
        s.repay{value: COST}(a); // late
        (,, uint32 onTime,) = s.accounts(a);
        assertEq(onTime, 0);
        assertEq(s.creditLimit(a), 3 * COST);
        assertTrue(pay(a)); // unfrozen
    }

    function test_thirdPartyRepayAndRefund() public {
        assertTrue(pay(a));
        vm.deal(app, 1 ether);
        uint256 before = app.balance;
        vm.prank(app); // game pays from player's rewards, overpays
        s.repay{value: 10 * COST}(a);
        (uint256 debt,,,) = s.accounts(a);
        assertEq(debt, 0);
        assertEq(before - app.balance, COST); // excess refunded
    }

    function test_partialRepayKeepsDueDate() public {
        assertTrue(pay(a));
        assertTrue(pay(a));
        (, uint32 due,,) = s.accounts(a);
        vm.deal(a, 1 ether);
        vm.prank(a);
        s.repay{value: COST}(a);
        (uint256 debt, uint32 due2, uint32 onTime,) = s.accounts(a);
        assertEq(debt, COST);
        assertEq(due2, due);
        assertEq(onTime, 0);
    }

    function test_repayWithoutDebtRefundsAndZeroReverts() public {
        vm.deal(a, 1 ether);
        vm.startPrank(a);
        s.repay{value: 1}(a); // someone else paid first: full refund, no revert
        assertEq(a.balance, 1 ether);
        vm.expectRevert(CreditSponsor.NothingToRepay.selector);
        s.repay(a);
    }

    /// Dust booked through plain willPay calls and repaid must not grow the credit line.
    function test_dustCannotFarmCredit() public {
        vm.deal(a, 1 ether);
        PaymentContext memory p = ctx(a, app, 0, 1);
        p.maxFeePerGas = 1;
        vm.startPrank(a);
        for (uint256 i; i < 100; i++) {
            assertTrue(s.willPay(p));
            s.repay{value: 1}(a);
        }
        assertEq(s.creditLimit(a), 3 * COST);
    }

    /// Whatever a user books and repays, each growth step has put at least a base line into the vault.
    function testFuzz_growthIsPaidFor(uint256 seed) public {
        vm.deal(a, 1000 ether);
        for (uint256 i; i < 30; i++) {
            seed = uint256(keccak256(abi.encode(seed)));
            PaymentContext memory p = ctx(a, app, 0, uint64(seed % 200_000));
            vm.prank(a);
            s.willPay(p);
            vm.prank(a);
            s.repay{value: 1 + (seed >> 64) % (5 * COST)}(a);
        }
        (,, uint32 steps,) = s.accounts(a);
        assertGe(reg.lockedBalanceOf(address(s)), uint256(steps) * s.baseLimit());
    }

    /// A 1 wei repay landing first must not break an app whose contract cannot receive refunds.
    function test_frontRunRepayCannotBreakAppRepay() public {
        assertTrue(pay(a));
        NoReceiveApp game = new NoReceiveApp();
        vm.deal(c, 1);
        vm.prank(c);
        s.repay{value: 1}(a);
        game.payFor{value: COST}(s, a);
        (uint256 debt,,,) = s.accounts(a);
        assertEq(debt, 0);
        assertEq(address(s).balance, 1); // the unreturnable wei waits for the owner
    }

    function test_repayWorksDuringVaultExit() public {
        s.fundAndLock{value: 1 ether}();
        assertTrue(pay(a));
        s.withdrawVault();
        vm.deal(a, 1 ether);
        vm.prank(a);
        s.repay{value: COST}(a); // the registry refuses deposits now, the user must still get out of debt
        (uint256 debt,,,) = s.accounts(a);
        assertEq(debt, 0);
        assertEq(address(s).balance, COST);
        s.claimVault();
        s.fundAndLock(); // locks everything the contract holds
        assertEq(reg.lockedBalanceOf(address(s)), 1 ether + COST);
    }

    function test_creditBack() public {
        assertTrue(pay(a));
        vm.prank(c);
        vm.expectRevert(CreditSponsor.OnlyOwner.selector);
        s.creditBack(a, 1);
        s.creditBack(a, COST / 2);
        (uint256 debt, uint32 due,,) = s.accounts(a);
        assertEq(debt, COST - COST / 2);
        assertEq(due, 1); // still owes the rest
        s.creditBack(a, 1 ether); // capped at the debt
        (debt, due,,) = s.accounts(a);
        assertEq(debt, 0);
        assertEq(due, 0);
        assertEq(s.creditLimit(a), 3 * COST); // not a repayment
    }

    function test_creditBackCannotLaunderLateDebt() public {
        vm.deal(a, 1 ether);
        for (uint256 i; i < 3; i++) assertTrue(pay(a));
        vm.prank(a);
        s.repay{value: 3 * COST}(a);
        assertEq(s.creditLimit(a), 4 * COST);
        assertTrue(pay(a));
        s.advanceEpoch();
        s.advanceEpoch();
        vm.prank(a);
        s.repay{value: COST - 1}(a); // late, and leaves 1 wei so the record is not reset yet
        s.creditBack(a, 1);
        assertEq(s.creditLimit(a), 3 * COST); // the late cycle still restarts the record
    }

    function test_twoStepOwnership() public {
        s.transferOwnership(c);
        assertEq(s.owner(), address(this)); // nothing changes until c accepts
        vm.prank(a);
        vm.expectRevert(CreditSponsor.OnlyOwner.selector);
        s.acceptOwnership();
        vm.prank(c);
        s.acceptOwnership();
        assertEq(s.owner(), c);
        vm.expectRevert(CreditSponsor.OnlyOwner.selector);
        s.setPaused(true);
    }

    function test_exampleGamePaysGasFromReward() public {
        RewardGame game = new RewardGame{value: 1 ether}(s);
        s.setTarget(address(game), true);
        address player = makeAddr("player"); // owns nothing
        vm.prank(player);
        vm.expectRevert("not enrolled");
        game.play();
        s.enroll(player, true);
        vm.startPrank(player);
        assertTrue(s.willPay(ctx(player, address(game), 0, GAS)));
        game.play();
        (uint256 debt,,,) = s.accounts(player);
        assertEq(debt, 0);
        assertEq(player.balance, game.REWARD() - COST);
        assertEq(reg.lockedBalanceOf(address(s)), COST);
    }

    function test_pausedAndAdmin() public {
        s.setPaused(true);
        assertFalse(pay(a));
        vm.prank(c);
        vm.expectRevert(CreditSponsor.OnlyOwner.selector);
        s.setPaused(false);
        s.setRegistryMaxGasPrice(2 gwei);
        assertEq(reg.maxGasPriceOf(address(s)), 2 gwei);
    }

    function test_erc165Probes() public view {
        assertTrue(s.supportsInterface(0x01ffc9a7));
        assertFalse(s.supportsInterface(0xffffffff));
        assertTrue(s.supportsInterface(0x1e0cf379));
    }

    function testFuzz_debtNeverExceedsLimit(uint8 n, uint64 gas) public {
        gas = uint64(bound(gas, 21_000, 200_000));
        for (uint256 i; i < n % 20; i++) {
            vm.prank(a);
            s.willPay(ctx(a, app, 0, gas));
        }
        (uint256 debt,,,) = s.accounts(a);
        assertLe(debt, s.creditLimit(a));
    }
}
