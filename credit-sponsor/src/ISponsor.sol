// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// Matches the starter kit v0.20.0 interface for Atlantic v0.19.0 (selector 0x1e0cf379).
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
    uint256 effectivePriorityFeePerGas;
    Call[] calls;
    bytes payerData;
}

interface ISponsor {
    function willPay(PaymentContext calldata ctx) external returns (bool);
}

interface ISponsorRegistry {
    function lockFor(address payer) external payable;
    function setMaxGasPrice(uint256 maxGasPrice) external;
    function withdraw(uint256 amount) external;
    function claim() external;
    function lockedBalanceOf(address payer) external view returns (uint256);
}
