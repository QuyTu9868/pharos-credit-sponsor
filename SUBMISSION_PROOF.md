# Submission proof: CreditSponsor (Track 1)

Network: Pharos Atlantic testnet, chain 688689. Explorer: https://atlantic.pharosscan.xyz/tx/<hash>

| Item | Address |
| --- | --- |
| CreditSponsor (this project) | `0x921C48176ea5c231d36a12c2F9402eb44eE6ABaE` (registry `maxGasPrice` 2 gwei) |
| ChallengeSponsor (organizer) | `0xfa219F1493D5ee63cEbC266327E40F0A299D431B` |
| ReferenceApp (target) | `0x8C8bd92385A2945b1C9Dc3e6E33b4b24E09c0983` |
| Wallet A / B / C | `0x5ef5…fe28` / `0x2080…31EF` / `0x3245…f803` |

## 1. On-chain boundaries against ChallengeSponsor

Run with starter kit v0.20.0 (`challenge:01`, `challenge:02`). Raw output: `evidence/challenge-sponsor/`. Both verdicts: `allPassed: true`.

| Case | Tx | Status | gasUsed | Who paid | Sender balance delta |
| --- | --- | --- | --- | --- | --- |
| C spoofs A's sponsorship | `0xb57b42e3…85d1` | 0x0, declined | 29,120 | C (sender) | -0.00002912 PROS |
| A tampers with the call | `0xa7ead3b9…2548` | 0x0, declined | 27,399 | A (sender) | -0.000027399 PROS |
| A approved, then app reverts (`run(0)`) | `0xa9a2efc5…83ea4` | 0x0, reverted | 34,233 | Sponsor | 0 |
| A calls `willPay` directly (type 0x02) | `0x66db82ff…f62d` | 0x1 | 29,950 | A (sender) | -0.00002995 PROS |
| **B control `run(1)`** | `0x85898119…903c` | **0x1** | 34,266 | Sponsor | **0** |

Effective gas price was 1 gwei for every tx.

## 2. Fee attribution

- **Declined by the sponsor:** the tx is still included with status 0x0, and the **sender** pays its gas. The sender's balance drops by exactly `gasUsed × 1 gwei`, and A's and B's quotas are untouched. This differs from the proposal text, where a failed authorization makes the tx invalid. Atlantic v0.19 includes it.
- **Approved, then the app reverts:** the **sponsor** pays, the sender's balance delta is 0, and quota is still spent. The quota reserve was `gasLimit × maxFee = 150,000 × 10 gwei = 0.0015 PROS`, while the actual fee was `34,233 × 1 gwei ≈ 0.000034 PROS`. That is about 44 times more than the gas really cost.
- **Direct `willPay` call by A (type 0x02):** A pays as a normal tx and no sponsor budget moves.

CreditSponsor also books the worst case, `gasLimit × maxFeePerGas`, because `willPay` must stay deterministic and cannot read `block.basefee`. It limits the overcharge in two ways: a 200k per-tx gas cap, and a 2 gwei registry price cap, so a signed `maxFeePerGas` above 2 gwei is rejected before inclusion.

## 3. CreditSponsor boundaries

**Live preflight on Atlantic** (`node scripts/onchain-preflight.mjs`, `eth_call` against the deployed contract at a stated block, no keys). Output: `evidence/onchain-preflight.json`. All 7 cases matched.

| Case | Decision | Reason |
| --- | --- | --- |
| B: enrolled, allowlisted, within credit | accept | |
| C calls `willPay` posing as A | reject | caller is not the sender |
| C: never enrolled (throwaway wallet) | reject | not enrolled |
| A targets a non-allowlisted contract | reject | target not allowed |
| A attaches nonzero value | reject | bad shape |
| A gasLimit 300k over the 200k cap | reject | gas over cap |
| A at the cap | accept | |

**Full lifecycle, local** (`forge script script/Simulate.s.sol --tc Simulate`). Output: `credit-sponsor/evidence/preflight-decisions.json`. 12 cases: credit fills, over limit declined, repay grows the limit, overdue frozen.

**Setup txs:**

| Step | Tx |
| --- | --- |
| Deploy | `0x5566acfbd93d7ca4fe4dd5f5013ed3a06ab821ea6a98532b2f761b4a831e53ef` |
| Allowlist ReferenceApp | `0x60e01f15837eae2d6bba0b9aeb104e52bbf16322853e3e6176fe223f6debccb1` |
| Registry `setMaxGasPrice(2 gwei)` | `0x1d1fc1d7e9f0484495cbdb53942b4c20dad114dd66eb67c747810d747586c56c` |
| Enroll A | `0x375895ced799c2da6a408c40f411aa65475730d4f3a03b06c308b322b867a46d` |
| Enroll B | `0xe4beea5f5017c39a4c1aad6486559ca04da9c79d345683058b5a9fa97c737729` |

An earlier deployment (`0x0028…085b`) read `block.timestamp`/`block.basefee` in `willPay` and had no vault exit. It was replaced after the Pharos review and is never funded.

**Pending vault funding:** `node scripts/credit-boundaries.mjs --broadcast` will run these sponsored txs:

1. B control.
2. A's app revert that still books debt.
3. A fills its credit line.
4. A goes over the limit and is declined.
5. A repays.
6. A is sponsored again.

The output goes to `evidence/credit-boundaries.json`.

## Reproduce

```bash
cd credit-sponsor && forge install foundry-rs/forge-std --no-git && forge test
forge script script/Simulate.s.sol --tc Simulate
cd .. && npm ci && node scripts/onchain-preflight.mjs
```

No private keys are included in this repository.
