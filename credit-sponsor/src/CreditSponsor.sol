// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ISponsor, ISponsorRegistry, PaymentContext} from "./ISponsor.sol";

/// @title CreditSponsor - "use now, pay gas later" for Pharos 0x53 sponsored transactions.
/// @notice The sponsor fronts gas and books it as the sender's debt. Each enrolled user has a credit
/// line that grows as they repay on time and freezes after a missed due date. Repayments (by the user
/// or by any app on their behalf) are locked straight back into the SponsorRegistry vault.
contract CreditSponsor is ISponsor {
    /// Why a request is declined. OK means it would be sponsored.
    enum Decision {
        OK,
        PAUSED,
        CALLER_NOT_SENDER,
        BAD_SHAPE,
        TARGET_NOT_ALLOWED,
        GAS_OVER_CAP,
        OVERDUE,
        OVER_CREDIT_LIMIT,
        NOT_ENROLLED
    }

    /// Exactly one storage slot: willPay writes only this, so different users' txs stay parallel.
    struct Account {
        uint96 debt;
        uint32 dueEpoch; // 0 when debt is 0
        uint32 onTimeRepays; // growth steps earned
        uint96 onTimePaid; // repaid on time since the last growth step
    }

    ISponsorRegistry public immutable registry;

    address public owner;
    bool public paused;
    uint64 public maxGasLimit; // per-tx cap, stops one inflated gasLimit from eating a whole credit line

    uint96 public baseLimit; // credit line of a newly enrolled user, in wei
    uint96 public limitStep; // extra credit per growth step
    uint32 public termEpochs; // epochs from first unpaid charge to due date
    uint32 public epoch; // owner-bumped billing clock: willPay must not read block.timestamp

    uint96 public maxLimit; // credit line ceiling
    address public pendingOwner;

    mapping(address => Account) public accounts;
    mapping(address => bool) public allowedTarget;
    // Only wallets an app vouched for get credit, so fresh throwaway wallets get nothing (anti-sybil).
    mapping(address => bool) public enrolled;
    mapping(address => bool) public isEnroller;

    event Charged(address indexed user, address indexed target, uint256 cost, uint256 debt, uint32 dueEpoch);
    event Repaid(address indexed user, address indexed payer, uint256 amount, uint256 debt, bool onTime);
    event CreditedBack(address indexed user, uint256 amount, uint256 debt);
    event RelockNeeded(uint256 amount); // the registry refused a deposit, the PROS wait in this contract
    event RefundFailed(address indexed payer, uint256 amount); // ditto, the owner returns it with sweep
    event Enrolled(address indexed user, address indexed by, bool on);
    event EpochAdvanced(uint32 epoch);
    event OwnershipTransferred(address indexed from, address indexed to);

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
        uint96 _baseLimit,
        uint96 _limitStep,
        uint96 _maxLimit,
        uint32 _termEpochs
    ) {
        registry = ISponsorRegistry(_registry);
        owner = msg.sender;
        _setPolicy(_maxGasLimit, _baseLimit, _limitStep, _maxLimit, _termEpochs);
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

    /// @notice What willPay would answer and why. Call it with eth_call from the user's address.
    function decide(PaymentContext calldata ctx) public view returns (Decision) {
        if (paused) return Decision.PAUSED;
        // A plain call from someone else must not be able to book debt on a victim.
        if (msg.sender != ctx.sender) return Decision.CALLER_NOT_SENDER;
        if (ctx.calls.length != 1 || ctx.calls[0].value != 0) return Decision.BAD_SHAPE;
        if (!allowedTarget[ctx.calls[0].to]) return Decision.TARGET_NOT_ALLOWED;
        if (ctx.gasLimit > maxGasLimit) return Decision.GAS_OVER_CAP;
        if (!enrolled[ctx.sender]) return Decision.NOT_ENROLLED;
        if (isOverdue(ctx.sender)) return Decision.OVERDUE;
        if (accounts[ctx.sender].debt + _cost(ctx) > creditLimit(ctx.sender)) return Decision.OVER_CREDIT_LIMIT;
        return Decision.OK;
    }

    function supportsInterface(bytes4 id) external pure returns (bool) {
        return id == 0x01ffc9a7 || id == type(ISponsor).interfaceId; // ERC-165 + willPay (0x1e0cf379)
    }

    // ---------------------------------------------------------------- sponsorship

    /// @dev The protocol calls this with msg.sender == ctx.sender. Writes persist when we return
    /// true, even if the tx body later reverts, which is exactly right: the gas was spent.
    function willPay(PaymentContext calldata ctx) external returns (bool) {
        if (decide(ctx) != Decision.OK) return false;

        uint256 cost = _cost(ctx);
        Account storage a = accounts[ctx.sender];
        if (a.debt == 0) a.dueEpoch = epoch + termEpochs;
        a.debt += uint96(cost); // decide() bounded debt + cost by maxLimit, a uint96
        emit Charged(ctx.sender, ctx.calls[0].to, cost, a.debt, a.dueEpoch);
        return true;
    }

    /// @dev Worst-case fee from signed fields only (block.basefee would break determinism). The
    /// registry settles the real gasUsed * effectiveGasPrice; creditBack returns the difference.
    function _cost(PaymentContext calldata ctx) private pure returns (uint256) {
        return uint256(ctx.gasLimit) * ctx.maxFeePerGas;
    }

    // ---------------------------------------------------------------- repayment

    /// @notice Pay down `user`'s debt. Anyone can pay: the user, or a game/app out of the user's rewards.
    /// Excess is refunded; the repaid amount is locked back into the sponsor vault. A small repayment
    /// landing first never makes an app's repay revert, even if the app cannot receive the refund.
    function repay(address user) external payable {
        if (msg.value == 0) revert NothingToRepay();
        Account storage a = accounts[user];
        uint256 amount = msg.value > a.debt ? a.debt : msg.value;

        if (amount > 0) {
            bool onTime = epoch <= a.dueEpoch;
            a.debt -= uint96(amount);
            if (onTime) _grow(a, user, amount);
            if (a.debt == 0) {
                a.dueEpoch = 0;
                if (!onTime) (a.onTimeRepays, a.onTimePaid) = (0, 0); // paid late: the record restarts
            }
            emit Repaid(user, msg.sender, amount, a.debt, onTime);

            // During a vault exit the registry refuses deposits. The user still gets out of debt.
            try registry.lockFor{value: amount}(address(this)) {}
            catch {
                emit RelockNeeded(amount);
            }
        }
        if (msg.value > amount) {
            (bool ok,) = msg.sender.call{value: msg.value - amount}("");
            if (!ok) emit RefundFailed(msg.sender, msg.value - amount);
        }
    }

    /// @dev One growth step costs a full credit line repaid on time. Booking and repaying dust
    /// through direct willPay calls therefore earns nothing: the line grows only for PROS the vault got.
    function _grow(Account storage a, address user, uint256 amount) private {
        uint256 limit = creditLimit(user);
        if (limit == 0) return; // no longer enrolled
        uint256 paid = a.onTimePaid + amount;
        if (paid >= limit) {
            a.onTimeRepays++;
            paid = 0;
        }
        a.onTimePaid = uint96(paid);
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

    function setPolicy(uint64 _maxGasLimit, uint96 _baseLimit, uint96 _limitStep, uint96 _maxLimit, uint32 _termEpochs)
        external
        onlyOwner
    {
        _setPolicy(_maxGasLimit, _baseLimit, _limitStep, _maxLimit, _termEpochs);
    }

    function _setPolicy(uint64 _maxGasLimit, uint96 _baseLimit, uint96 _limitStep, uint96 _maxLimit, uint32 _termEpochs)
        private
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

    /// @notice Lower a user's debt without payment: the gap between booked and real fees, read from
    /// receipts, or a write-off. Capped at the debt, does not count as a repayment.
    function creditBack(address user, uint256 amount) external onlyOwner {
        Account storage a = accounts[user];
        if (amount > a.debt) amount = a.debt;
        bool late = isOverdue(user);
        a.debt -= uint96(amount);
        if (a.debt == 0) {
            a.dueEpoch = 0;
            if (late) (a.onTimeRepays, a.onTimePaid) = (0, 0); // same rule as a late repay
        }
        emit CreditedBack(user, amount, a.debt);
    }

    function transferOwnership(address to) external onlyOwner {
        pendingOwner = to;
    }

    function acceptOwnership() external {
        if (msg.sender != pendingOwner) revert OnlyOwner();
        emit OwnershipTransferred(owner, msg.sender);
        (owner, pendingOwner) = (msg.sender, address(0));
    }

    // ---------------------------------------------------------------- vault

    /// @notice Locks msg.value plus any PROS waiting in this contract (see RelockNeeded).
    function fundAndLock() external payable onlyOwner {
        registry.lockFor{value: address(this).balance}(address(this));
    }

    /// @dev The registry keys maxGasPrice by msg.sender, so the sponsor contract must call it itself.
    function setRegistryMaxGasPrice(uint256 p) external onlyOwner {
        registry.setMaxGasPrice(p);
    }

    /// @notice Starts a full exit; sponsorship stops meanwhile. Reads the balance here because anyone
    /// can lock 1 wei for this sponsor, which would make a caller-supplied amount stale and revert.
    function withdrawVault() external onlyOwner {
        registry.withdraw(registry.lockedBalanceOf(address(this)));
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
