// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {CreditSponsor} from "../src/CreditSponsor.sol";
import {PaymentContext, Call} from "../src/ISponsor.sol";

contract RegistryMock {
    mapping(address => uint256) public lockedBalanceOf;
    mapping(address => uint256) public maxGasPriceOf;

    function lockFor(address payer) external payable {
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

contract CreditSponsorTest is Test {
    RegistryMock reg;
    CreditSponsor s;
    address app = address(0xA11);
    address a = address(0xA);
    address c = address(0xC);

    uint64 constant GAS = 100_000;
    uint256 constant FEE = 1 gwei;
    uint256 constant COST = uint256(GAS) * FEE; // 0.0001 PHRS

    function setUp() public {
        reg = new RegistryMock();
        // maxGas 200k, base line = 3 txs, +1 tx per on-time repay, max 5 txs, due 1 epoch later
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
        (uint256 debt,,) = s.accounts(a);
        assertEq(debt, uint256(GAS) * 3 * FEE); // gasLimit * maxFeePerGas
    }

    function test_willPayIgnoresBlockContext() public {
        // Same input must give the same decision and charge whatever the block looks like.
        uint256 snap = vm.snapshotState();
        assertTrue(pay(a));
        (uint256 d1,,) = s.accounts(a);
        vm.revertToState(snap);
        vm.warp(block.timestamp + 365 days);
        vm.roll(block.number + 1_000_000);
        vm.fee(500 gwei);
        assertTrue(pay(a));
        (uint256 d2,,) = s.accounts(a);
        assertEq(d1, d2);
    }

    /// Atlantic runs txs in parallel and serialises those that write the same slot. willPay must
    /// only write the sender's own Account slots, so two users never block each other.
    function test_willPayWritesOnlySenderSlots() public {
        address b = address(0xB);
        s.enroll(b, true);
        assertTrue(pay(b)); // b already has debt, so a's writes can't hide behind a fresh slot

        vm.record();
        assertTrue(pay(a));
        (, bytes32[] memory writes) = vm.accesses(address(s));

        // Account{debt; dueEpoch,onTimeRepays} lives at keccak(a, slot of `accounts`) and the next slot.
        bytes32 base = keccak256(abi.encode(a, uint256(7))); // `accounts` is slot 7 (forge inspect CreditSponsor storageLayout)
        for (uint256 i; i < writes.length; i++) {
            assertTrue(writes[i] == base || writes[i] == bytes32(uint256(base) + 1), "willPay wrote a shared slot");
        }
        assertGt(writes.length, 0);
    }

    function test_vaultExitRoundTrip() public {
        s.fundAndLock{value: 1 ether}();
        vm.prank(c);
        vm.expectRevert(CreditSponsor.OnlyOwner.selector);
        s.withdrawVault(1 ether);
        s.withdrawVault(1 ether);
        s.claimVault(); // PROS land in the sponsor via receive()
        assertEq(address(s).balance, 1 ether);
        address payable to = payable(makeAddr("treasury"));
        s.sweep(to);
        assertEq(to.balance, 1 ether);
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
        (uint256 debt, uint64 dueEpoch,) = s.accounts(a);
        assertEq(debt, COST);
        assertEq(dueEpoch, s.epoch() + 1);
    }

    function test_rejectsOverCreditLimit() public {
        assertTrue(pay(a));
        assertTrue(pay(a));
        assertTrue(pay(a));
        assertFalse(pay(a)); // 4th tx exceeds 3-tx line
        (uint256 debt,,) = s.accounts(a);
        assertEq(debt, 3 * COST); // rejection booked nothing
    }

    function test_rejectsSpoofedCaller() public {
        // C calls willPay directly pretending to be A: must not touch A's debt
        vm.prank(c);
        assertFalse(s.willPay(ctx(a, app, 0, GAS)));
        (uint256 debt,,) = s.accounts(a);
        assertEq(debt, 0);
    }

    function test_rejectsWrongTargetValueAndGas() public {
        vm.startPrank(a);
        assertFalse(s.willPay(ctx(a, address(0xBAD), 0, GAS)));
        assertFalse(s.willPay(ctx(a, app, 1, GAS)));
        assertFalse(s.willPay(ctx(a, app, 0, 300_000)));
        vm.stopPrank();
        (uint256 debt,,) = s.accounts(a);
        assertEq(debt, 0);
    }

    function test_repayReopensCreditAndGrowsLimit() public {
        for (uint256 i; i < 3; i++) assertTrue(pay(a));
        vm.deal(a, 1 ether);
        vm.prank(a);
        s.repay{value: 3 * COST}(a);
        (uint256 debt,, uint32 onTime) = s.accounts(a);
        assertEq(debt, 0);
        assertEq(onTime, 1);
        assertEq(s.creditLimit(a), 4 * COST);
        assertEq(reg.lockedBalanceOf(address(s)), 3 * COST); // repayment refilled the vault
        assertTrue(pay(a));
    }

    function test_limitCapped() public {
        vm.deal(a, 1 ether);
        for (uint256 i; i < 5; i++) {
            assertTrue(pay(a));
            vm.prank(a);
            s.repay{value: COST}(a);
        }
        assertEq(s.creditLimit(a), 5 * COST);
    }

    function test_overdueFreezesAndLateRepayResetsScore() public {
        vm.deal(a, 1 ether);
        assertTrue(pay(a));
        vm.prank(a);
        s.repay{value: COST}(a); // on time, score 1
        assertTrue(pay(a));
        s.advanceEpoch();
        s.advanceEpoch(); // now past the due epoch
        assertTrue(s.isOverdue(a));
        assertEq(s.availableCredit(a), 0);
        assertFalse(pay(a)); // frozen
        vm.prank(a);
        s.repay{value: COST}(a); // late
        (,, uint32 onTime) = s.accounts(a);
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
        (uint256 debt,,) = s.accounts(a);
        assertEq(debt, 0);
        assertEq(before - app.balance, COST); // excess refunded
    }

    function test_partialRepayKeepsDueDate() public {
        assertTrue(pay(a));
        assertTrue(pay(a));
        (, uint64 due,) = s.accounts(a);
        vm.deal(a, 1 ether);
        vm.prank(a);
        s.repay{value: COST}(a);
        (uint256 debt, uint64 due2, uint32 onTime) = s.accounts(a);
        assertEq(debt, COST);
        assertEq(due2, due);
        assertEq(onTime, 0);
    }

    function test_repayNothingReverts() public {
        vm.deal(a, 1 ether);
        vm.prank(a);
        vm.expectRevert(CreditSponsor.NothingToRepay.selector);
        s.repay{value: 1}(a);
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
        (uint256 debt,,) = s.accounts(a);
        assertLe(debt, s.creditLimit(a));
    }
}
