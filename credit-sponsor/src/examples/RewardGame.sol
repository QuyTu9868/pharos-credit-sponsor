// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {CreditSponsor} from "../CreditSponsor.sol";

/// @notice Example integration: every play earns REWARD, the player's gas debt is paid out of it first
/// and the rest goes to the player. The player never needs PROS of their own.
contract RewardGame {
    uint256 public constant REWARD = 0.001 ether; // keep it above maxGasLimit * signed maxFeePerGas
    uint256 public constant MAX_PLAYS = 10; // per player, so one wallet cannot drain the pot
    CreditSponsor public immutable sponsor;
    mapping(address => uint256) public plays;

    constructor(CreditSponsor _sponsor) payable {
        sponsor = _sponsor;
    }

    function play() external {
        require(sponsor.enrolled(msg.sender), "not enrolled"); // or throwaway wallets drain the pot
        require(++plays[msg.sender] <= MAX_PLAYS, "no plays left");
        (uint96 debt,,,) = sponsor.accounts(msg.sender);
        uint256 due = debt < REWARD ? debt : REWARD; // exact amount, so nothing is refunded here
        if (due > 0) sponsor.repay{value: due}(msg.sender);
        (bool ok,) = msg.sender.call{value: REWARD - due}("");
        require(ok, "payout failed");
    }
}
