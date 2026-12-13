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

CreditSponsor also books the worst case, `gasLimit × maxFeePerGas`, because `willPay` must stay deterministic and cannot read `block.basefee`. It limits the overcharge in two ways. First, a 150k per-tx gas cap. On-chain, a sponsored `run(1)` including `willPay` used 93,773 gas on a wallet's first charge (cold storage writes) and 56,333 on later ones. Second, a 2 gwei registry price cap, so a signed `maxFeePerGas` above 2 gwei is rejected before inclusion. Clients sign 1.5 gwei. Each charge books 150k × 1.5 gwei = 0.000225 PROS, which is 2.4x to 4x the real fee (table in section 3).

## 3. CreditSponsor boundaries

**Live preflight on Atlantic** (`node scripts/onchain-preflight.mjs`, `eth_call` against the deployed contract at a stated block, no keys). Output: `evidence/onchain-preflight.json`. All 7 cases matched.

| Case | Decision | Reason |
| --- | --- | --- |
| B: enrolled, allowlisted, within credit | accept | |
| C calls `willPay` posing as A | reject | caller is not the sender |
| C: never enrolled (throwaway wallet) | reject | not enrolled |
| A targets a non-allowlisted contract | reject | target not allowed |
| A attaches nonzero value | reject | bad shape |
| A gasLimit 200k over the 150k cap | reject | gas over cap |
| A at the 150k cap | accept | |

**Full lifecycle, local** (`forge script script/Simulate.s.sol --tc Simulate`). Output: `credit-sponsor/evidence/preflight-decisions.json`. 12 cases: credit fills, over limit declined, repay grows the limit, overdue frozen.

**Setup txs:**

| Step | Tx |
| --- | --- |
| Deploy | `0x5566acfbd93d7ca4fe4dd5f5013ed3a06ab821ea6a98532b2f761b4a831e53ef` |
| Allowlist ReferenceApp | `0x60e01f15837eae2d6bba0b9aeb104e52bbf16322853e3e6176fe223f6debccb1` |
| Registry `setMaxGasPrice(2 gwei)` | `0x1d1fc1d7e9f0484495cbdb53942b4c20dad114dd66eb67c747810d747586c56c` |
| Enroll A | `0x375895ced799c2da6a408c40f411aa65475730d4f3a03b06c308b322b867a46d` |
| Enroll B | `0xe4beea5f5017c39a4c1aad6486559ca04da9c79d345683058b5a9fa97c737729` |
| `setPolicy`: gas cap 200k → 150k | `0xdd6db5175afd73ff2e5db5e96cc61cd523d28c02f4a2fc60fc315ba7614193f5` |

An earlier deployment (`0x0028…085b`) read `block.timestamp`/`block.basefee` in `willPay` and had no vault exit. It was replaced after the Pharos review and is never funded.

**Real sponsored txs on our own vault** (`node scripts/credit-boundaries.mjs --broadcast`). Pharos locked 45 PROS for the sponsor in `0xf51569a0f662a634dc6c025b03307aa00fba1f4c759a4878e18ddc9791af37a6`. Output with block heights, debts and balances before/after: `evidence/credit-boundaries.json`.

| Step | Tx | Status | Debt change (PROS) | Real fee (PROS) | Gas paid by |
| --- | --- | --- | --- | --- | --- |
| **B control: run(1)** | `0xd224f2e35ec3ad549adf594c2b6b5c468a7607a54a603bc076046bbc20ec7966` | 0x1 | +0.000225 | 0.000093773 | sponsor |
| A revert: run(0) still books debt | `0x59e5ebafd34b67017ce54a429c126e2196d403e0f4b6a325b2835d47fa771510` | 0x0 | +0.000225 | 0.00009374 | sponsor |
| A fill 1 | `0x4ce6c9af96144088846823dd18ef2c3ac73cc0834677314fd31bc0330108204a` | 0x1 | +0.000225 | 0.000056333 | sponsor |
| A fill 2 | `0xddf12cbb554ce193c4c5772ad010215fb0820c07aa934537e3be4e4bd53352d2` | 0x1 | +0.000225 | 0.000056333 | sponsor |
| A fill 3 | `0x5414f82ce04406e67bd9830ab70b4de25ddd15a19ecf6c29961f6bef05dd364e` | 0x1 | +0.000225 | 0.000056333 | sponsor |
| A fill 4 | `0x3d8422b98cf9dd87f2da85ac4a4a460251ebf1c93a5d8bfa7d9877b47064b604` | 0x1 | +0.000225 | 0.000056333 | sponsor |
| A over credit limit: declined | `0x68041c6dce919e382427ca9f7dee61799576e94e1083781f052c017e61f7e65b` | 0x0 | +0 | 0.000050728 | sender |
| **App repays A's debt** (third party, A spends 0) | `0x66bdfa8452774667a5c82a8a1726dcbbc24e2f0bcccd80a1cba47372c41e1385` | 0x1 | -0.001125 | | app |
| A after repay: credit reopened and limit grown | `0xc33cb7b61e9e211e31d3461a216ff8d561620a96109cfb8c1fb2118ef4d1be3b` | 0x1 | +0.000225 | 0.000076673 | sponsor |
| Zero wallet activated, drained to 0 PROS | `0xab9b8c51636ff6066bdd7b3e21fdd293a091b3159c0923841e8bd2aa0540e63d` | 0x1 | | | |
| App enrolls the zero wallet | `0xc2cb5b31a9788c8cb60186ae84decf23c69ca23992d23a2430c358b7932623ec` | 0x1 | | | app |
| **0-PROS wallet calls the app gas-free** | `0xc5c1e31f34e2fb9bc5037ce196f72a8b6cb0c9a6cbc4574600909b1db4e97e03` | 0x1 | +0.000225 | 0.000093773 | sponsor |

What this shows:

- **Over the limit is declined.** A's debt stays at 0.001125 PROS, the vault pays nothing, and A pays that tx's gas.
- **A reverted call still books debt.** The vault really spent the gas, so the user owes it.
- **Repayment reopens credit and grows the line.** After the app repaid on time, A's limit went from 0.0012 to 0.0016 PROS.
- **A wallet holding exactly 0 PROS used the app.** Its balance was 0 before and after.
- **The vault reconciles to the wei.** 45 PROS − 0.000583291 (sum of the sponsored fees above) + 0.001125 (repaid debt) = 45.000541709 PROS, which is exactly `lockedBalanceOf(sponsor)` after the run.

## Reproduce

```bash
cd credit-sponsor && forge install foundry-rs/forge-std --no-git && forge test
forge script script/Simulate.s.sol --tc Simulate
cd .. && npm ci && node scripts/onchain-preflight.mjs
```

No private keys are included in this repository.
