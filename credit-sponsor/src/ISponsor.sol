// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// Field order follows PharosNetwork/pharos-proposal sponsored_transaction.md.
/// shortcut: the starter kit uses (contextFlags, gasLimit, maxFeePerGas) in slots 4-6 with the same selector;
/// confirm on Atlantic before mainnet-style use, swap the two structs if the kit is right.
struct Call {
    address to;
    uint256 value;
    bytes data;
}

struct PaymentContext {
    uint256 chainId;
    address sender;
    uint64 nonce;
    uint64 gasLimit;
    uint256 maxFeePerGas;
    uint256 maxPriorityFeePerGas;
    Call[] calls;
    bytes payerData;
}

interface ISponsor {
    function willPay(PaymentContext calldata ctx) external returns (bool);
}

interface ISponsorRegistry {
    function lockFor(address payer) external payable;
    function setMaxGasPrice(uint256 maxGasPrice) external;
    function lockedBalanceOf(address payer) external view returns (uint256);
}
