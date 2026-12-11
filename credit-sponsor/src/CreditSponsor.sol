// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ISponsor, ISponsorRegistry, PaymentContext, Call} from "./ISponsor.sol";

/// @title CreditSponsor - "use now, pay gas later" for Pharos 0x53 sponsored transactions.
/// @notice The sponsor fronts gas and books it as the sender's debt. Each user has a credit line
/// that grows with on-time repayments and freezes after a missed due date. Repayments (by the user
/// or by any app on their behalf) are locked straight back into the SponsorRegistry vault.
contract CreditSponsor is ISponsor {
    ISponsorRegistry public immutable registry;
    address public owner;
    bool public paused;

    mapping(address => bool) public allowedTarget;
    uint64 public maxGasLimit; // per-tx cap, stops one inflated gasLimit from eating a whole credit line
    uint256 public baseLimit; // credit line for a new user, in wei
    uint256 public limitStep; // extra credit per on-time repayment
    uint256 public maxLimit; // credit line ceiling
    uint64 public termEpochs; // epochs from first unpaid charge to due date
    // willPay must be deterministic (no block.timestamp), so time is an owner-bumped counter.
    uint64 public epoch;

    struct Account {
        uint256 debt;
        uint64 dueEpoch; // 0 when debt is 0
        uint32 onTimeRepays;
    }

    mapping(address => Account) public accounts;
    // Only wallets an app vouched for get credit, so fresh throwaway wallets get nothing (anti-sybil).
    mapping(address => bool) public enrolled;
    mapping(address => bool) public isEnroller;

    event Charged(address indexed user, address indexed target, uint256 cost, uint256 debt, uint64 dueEpoch);
    event Rejected(address indexed user, uint8 reason); // only visible in eth_call simulations, rejection rolls back
    event Repaid(address indexed user, address indexed payer, uint256 amount, uint256 debt, bool onTime);

    // Reject reasons, so simulations and scripts can explain a "false"
    uint8 constant R_PAUSED = 1;
    uint8 constant R_CALLER = 2;
    uint8 constant R_SHAPE = 3;
    uint8 constant R_TARGET = 4;
    uint8 constant R_GAS = 5;
    uint8 constant R_OVERDUE = 6;
    uint8 constant R_LIMIT = 7;
    uint8 constant R_NOT_ENROLLED = 8;

    event Enrolled(address indexed user, address indexed by, bool on);
    event EpochAdvanced(uint64 epoch);

    error OnlyOwner();
    error OnlyEnroller();
    error NothingToRepay();

    modifier onlyOwner() {
        if (msg.sender != owner) revert OnlyOwner();
        _;
    }

    constructor(
        address _registry,
        uint64 _maxGasLimit,
        uint256 _baseLimit,
        uint256 _limitStep,
        uint256 _maxLimit,
        uint64 _termEpochs
    ) {
        registry = ISponsorRegistry(_registry);
        owner = msg.sender;
        maxGasLimit = _maxGasLimit;
        baseLimit = _baseLimit;
        limitStep = _limitStep;
        maxLimit = _maxLimit;
        termEpochs = _termEpochs;
    }

    // ---------------------------------------------------------------- views

    function creditLimit(address user) public view returns (uint256) {
        if (!enrolled[user]) return 0;
        uint256 l = baseLimit + uint256(accounts[user].onTimeRepays) * limitStep;
        return l > maxLimit ? maxLimit : l;
    }

    function isOverdue(address user) public view returns (bool) {
        Account storage a = accounts[user];
        return a.debt > 0 && epoch > a.dueEpoch;
    }

    function availableCredit(address user) external view returns (uint256) {
        if (isOverdue(user)) return 0;
        uint256 l = creditLimit(user);
        uint256 d = accounts[user].debt;
        return d >= l ? 0 : l - d;
    }

    function supportsInterface(bytes4 id) external pure returns (bool) {
        return id == 0x01ffc9a7 || id == type(ISponsor).interfaceId; // ERC-165 + willPay (0x1e0cf379)
    }

    // ---------------------------------------------------------------- sponsorship

    /// @dev The protocol calls this with msg.sender == ctx.sender. Writes persist when we return
    /// true, even if the tx body later reverts, which is exactly right: the gas was spent.
    function willPay(PaymentContext calldata ctx) external returns (bool) {
        if (paused) return _reject(ctx.sender, R_PAUSED);
        // A plain call from someone else must not be able to book debt on a victim.
        if (msg.sender != ctx.sender) return _reject(ctx.sender, R_CALLER);
        if (ctx.calls.length != 1 || ctx.calls[0].value != 0) return _reject(ctx.sender, R_SHAPE);
        if (!allowedTarget[ctx.calls[0].to]) return _reject(ctx.sender, R_TARGET);
        if (ctx.gasLimit > maxGasLimit) return _reject(ctx.sender, R_GAS);
        if (!enrolled[ctx.sender]) return _reject(ctx.sender, R_NOT_ENROLLED);
        if (isOverdue(ctx.sender)) return _reject(ctx.sender, R_OVERDUE);

        // Worst-case fee from signed fields only (block.basefee would break determinism).
        // The registry settles the real gasUsed * effectiveGasPrice afterwards.
        uint256 cost = uint256(ctx.gasLimit) * ctx.maxFeePerGas;
        Account storage a = accounts[ctx.sender];
        if (a.debt + cost > creditLimit(ctx.sender)) return _reject(ctx.sender, R_LIMIT);

        if (a.debt == 0) a.dueEpoch = epoch + termEpochs;
        a.debt += cost;
        emit Charged(ctx.sender, ctx.calls[0].to, cost, a.debt, a.dueEpoch);
        return true;
    }

    function _reject(address user, uint8 reason) private returns (bool) {
        emit Rejected(user, reason);
        return false;
    }

    // ---------------------------------------------------------------- repayment

    /// @notice Pay down `user`'s debt. Anyone can pay: the user, or a game/app out of the user's rewards.
    /// Excess is refunded; the repaid amount is locked back into the sponsor vault.
    function repay(address user) external payable {
        Account storage a = accounts[user];
        if (a.debt == 0 || msg.value == 0) revert NothingToRepay();

        uint256 amount = msg.value > a.debt ? a.debt : msg.value;
        a.debt -= amount;

        bool onTime = epoch <= a.dueEpoch;
        if (a.debt == 0) {
            a.dueEpoch = 0;
            // Clearing the full debt on time grows the line; clearing it late resets the record.
            a.onTimeRepays = onTime ? a.onTimeRepays + 1 : 0;
        }
        emit Repaid(user, msg.sender, amount, a.debt, onTime);

        registry.lockFor{value: amount}(address(this));
        if (msg.value > amount) {
            (bool ok,) = msg.sender.call{value: msg.value - amount}("");
            require(ok, "refund failed");
        }
    }

    // ---------------------------------------------------------------- admin

    /// @notice An app (enroller) vouches for a real user, e.g. after signup or a captcha.
    function enroll(address user, bool on) external {
        if (msg.sender != owner && !isEnroller[msg.sender]) revert OnlyEnroller();
        enrolled[user] = on;
        emit Enrolled(user, msg.sender, on);
    }

    function setEnroller(address app, bool on) external onlyOwner {
        isEnroller[app] = on;
    }

    function setTarget(address target, bool allowed) external onlyOwner {
        allowedTarget[target] = allowed;
    }

    function setPolicy(uint64 _maxGasLimit, uint256 _baseLimit, uint256 _limitStep, uint256 _maxLimit, uint64 _termEpochs)
        external
        onlyOwner
    {
        maxGasLimit = _maxGasLimit;
        baseLimit = _baseLimit;
        limitStep = _limitStep;
        maxLimit = _maxLimit;
        termEpochs = _termEpochs;
    }

    /// @notice Moves the billing clock forward (e.g. once a day from a keeper). Debts past due freeze.
    function advanceEpoch() external onlyOwner {
        emit EpochAdvanced(++epoch);
    }

    function setPaused(bool _paused) external onlyOwner {
        paused = _paused;
    }

    /// @notice Owner-forgiven debt (e.g. promo). Does not touch the repayment record.
    function forgive(address user) external onlyOwner {
        accounts[user].debt = 0;
        accounts[user].dueEpoch = 0;
    }

    function fundAndLock() external payable onlyOwner {
        registry.lockFor{value: msg.value}(address(this));
    }

    /// @dev The registry keys maxGasPrice by msg.sender, so the sponsor contract must call it itself.
    function setRegistryMaxGasPrice(uint256 p) external onlyOwner {
        registry.setMaxGasPrice(p);
    }

    /// @notice Starts a full exit: the registry requires amount == whole locked balance. Sponsorship stops meanwhile.
    function withdrawVault(uint256 amount) external onlyOwner {
        registry.withdraw(amount);
    }

    /// @notice Finishes the exit after the registry delay; the PROS arrive at this contract via receive().
    function claimVault() external onlyOwner {
        registry.claim();
    }

    function sweep(address payable to) external onlyOwner {
        (bool ok,) = to.call{value: address(this).balance}("");
        require(ok, "sweep failed");
    }

    receive() external payable {}
}
