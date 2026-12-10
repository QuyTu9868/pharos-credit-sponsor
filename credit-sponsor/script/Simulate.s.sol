// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {Vm} from "forge-std/Vm.sol";
import {CreditSponsor} from "../src/CreditSponsor.sol";
import {PaymentContext, Call} from "../src/ISponsor.sol";

contract RegistryStub {
    mapping(address => uint256) public lockedBalanceOf;

    function lockFor(address payer) external payable {
        lockedBalanceOf[payer] += msg.value;
    }

    function setMaxGasPrice(uint256) external {}
}

/// Reproducible preflight decisions for CreditSponsor.willPay, no chain or keys needed:
///   forge script script/Simulate.s.sol
/// Writes evidence/preflight-decisions.json (inputs, decision, reason, debt before/after).
contract Simulate is Script {
    CreditSponsor s;
    address constant APP = 0x8C8bd92385A2945b1C9Dc3e6E33b4b24E09c0983; // challenge ReferenceApp
    address constant A = address(0xA);
    address constant B = address(0xB);
    address constant C = address(0xC);
    uint64 constant GAS = 100_000;
    uint256 constant FEE = 2 gwei;
    uint256 constant COST = uint256(GAS) * FEE;
    string[9] REASONS = ["", "PAUSED", "CALLER_NOT_SENDER", "BAD_SHAPE", "TARGET_NOT_ALLOWED", "GAS_OVER_CAP", "OVERDUE", "OVER_CREDIT_LIMIT", "NOT_ENROLLED"];
    string out = "[";
    uint256 n;

    function run() external {
        s = new CreditSponsor(address(new RegistryStub()), 200_000, 3 * COST, COST, 10 * COST, 1 days);
        s.setTarget(APP, true);
        s.enroll(A, true);
        s.enroll(B, true);
        vm.fee(FEE);
        vm.deal(A, 1 ether);

        check("B control: valid call within credit", B, B, APP, 0, GAS);
        check("C calls willPay posing as A", C, A, APP, 0, GAS);
        check("D: fresh wallet nobody enrolled (sybil)", address(0xD), address(0xD), APP, 0, GAS);
        check("A targets a non-allowlisted contract", A, A, address(0xBAD), 0, GAS);
        check("A attaches nonzero value", A, A, APP, 1, GAS);
        check("A inflates gasLimit over cap", A, A, APP, 0, 300_000);
        check("A charge 1/3", A, A, APP, 0, GAS);
        check("A charge 2/3", A, A, APP, 0, GAS);
        check("A charge 3/3 (line now full)", A, A, APP, 0, GAS);
        check("A over credit limit", A, A, APP, 0, GAS);
        vm.prank(A);
        s.repay{value: 3 * COST}(A);
        check("A after on-time repay (limit grew to 4 units)", A, A, APP, 0, GAS);
        vm.warp(block.timestamp + 1 days + 1);
        check("A overdue", A, A, APP, 0, GAS);

        vm.writeFile("evidence/preflight-decisions.json", string.concat(out, "\n]\n"));
        console.log("wrote evidence/preflight-decisions.json");
    }

    function check(string memory name, address caller, address sender, address to, uint256 value, uint64 gas) internal {
        Call[] memory calls = new Call[](1);
        calls[0] = Call(to, value, abi.encodeWithSignature("run(uint256)", 1));
        (uint256 debtBefore,,) = s.accounts(sender);

        vm.recordLogs();
        vm.prank(caller);
        bool ok = s.willPay(PaymentContext(688689, sender, 0, gas, FEE, 0, calls, ""));
        string memory reason = ok ? "OK" : "UNKNOWN";
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].topics[0] == keccak256("Rejected(address,uint8)")) {
                uint8 r = abi.decode(logs[i].data, (uint8));
                if (r < 9) reason = REASONS[r];
            }
        }
        (uint256 debtAfter,,) = s.accounts(sender);

        console.log(ok ? "ACCEPT" : "REJECT", reason, name);
        out = string.concat(out, n++ == 0 ? "\n" : ",\n", _inputs(name, caller, sender, to, value, gas));
        out = string.concat(
            out,
            ',"decision":"', ok ? "accept" : "reject", '","reason":"', reason,
            '","debtBefore":', vm.toString(debtBefore), ',"debtAfter":', vm.toString(debtAfter), "}"
        );
    }

    function _inputs(string memory name, address caller, address sender, address to, uint256 value, uint64 gas)
        internal
        pure
        returns (string memory)
    {
        return string.concat(
            '  {"case":"', name, '","caller":"', vm.toString(caller), '","sender":"', vm.toString(sender),
            '","to":"', vm.toString(to), '","value":', vm.toString(value), ',"gasLimit":', vm.toString(uint256(gas)),
            ',"maxFeePerGas":', vm.toString(FEE)
        );
    }
}
