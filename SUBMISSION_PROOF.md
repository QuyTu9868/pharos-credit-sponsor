# Submission proof: CreditSponsor (Track 1)

Network: Pharos Atlantic testnet, chain 688689. Look up any hash at https://atlantic.pharosscan.xyz/tx/<hash>

| Item | Address |
| --- | --- |
| **CreditSponsor (this project)** | `0x3492C55C33994A2303295374eB4D0EBE09B64833`, source verified on [Sourcify](https://repo.sourcify.dev/688689/0x3492C55C33994A2303295374eB4D0EBE09B64833) (exact match) |
| RewardGame (example app) | `0x94dD941aea41738ce37B3D560d7581897e2bc228` |
| SponsorRegistry | `0x6971878D08a820dCd2ac83a879752788aDE4F6C5` |
| ReferenceApp (organizer's target) | `0x8C8bd92385A2945b1C9Dc3e6E33b4b24E09c0983` |
| ChallengeSponsor (organizer) | `0xfa219F1493D5ee63cEbC266327E40F0A299D431B` |
| Wallet A / B / C | `0x5ef514219D6738e34D7148A083Da88DaaBeFfe28` / `0x2080a9DFD57c2b4352b5C14D4a724D019E5931EF` / `0x3245727C25D878f3d98Fa9a693c2C0F98884f803` |

**See it happen live:** https://gaslater.vercel.app sends real `0x53` txs from a fresh 0-PROS wallet. One run: `0x6a9927a4dfc3efdb346e3414347744a92b4e20851e5bb3fc62556da06f084245`.

**Recheck everything below without keys:** `npm ci && node scripts/verify-evidence.mjs`. It reads each tx from the chain and compares type, payer, status, fee, booked debt and the vault balance with `evidence/credit-boundaries.json`.

| Requirement | Evidence |
| --- | --- |
| Account B control tx | `0x11896fd55247e93159fdb5b7e21de42f35c1e1410e7ff3114b4bfe2e92186da5` (our sponsor), `0x85898119ead2b1920c79b1803e5e13e56dd03f69cdce4bea5a7079f252eb903c` (ChallengeSponsor) |
| Boundary 1: over the credit limit is declined | `0x720d6aa2ff95551c033d8f369f4fbff72f2a107c5ab4f9439a4f53aeac130adb` |
| Boundary 2: overdue wallet is frozen | `0x45d39084890c3cba2e02ae80d348cc67842e570ddd77485f0e73af96f981e023` |
| More: farming attempt, app revert, spoofing, tampering | sections 1 to 3 |

## 1. Our sponsor on its own vault

`node scripts/credit-boundaries.mjs --broadcast`, blocks 34634681 to 34634898. Each call books 200,000 gas × 1.5 gwei = 0.0003 PROS. "Decision" is what the contract's own `decide()` returned just before the tx. Amounts are in PROS.

**Sponsored txs (type 0x53):**

| Step | Tx | Status | Decision | Debt | Real fee | Gas paid by |
| --- | --- | --- | --- | --- | --- | --- |
| **B control: run(1)** | `0x11896fd55247e93159fdb5b7e21de42f35c1e1410e7ff3114b4bfe2e92186da5` | 0x1 | OK | 0 → 0.0003 | 0.000067824 | sponsor |
| A app revert: run(0) still books debt | `0x87e124915372cccc45c5c7d8c5f9b7e60a8456f9b1aea2a06f971acdfe82a78d` | 0x0 | OK | 0 → 0.0003 | 0.000067791 | sponsor |
| A uses credit: run(1) | `0x550c57d443dfaa5135b0d04e72bfb3bfa9019b6f2be26d2bece537689807b951` | 0x1 | OK | 0.0003 → 0.0006 | 0.000050233 | sponsor |
| A uses credit: run(1) | `0xdb32e413f6e562e3274a9e3fd5904d11af80b78224e4bea0bfb4535ddce82db2` | 0x1 | OK | 0.0006 → 0.0009 | 0.000050233 | sponsor |
| A uses credit: run(1) | `0x7956b5ea117c57b7fd758f323a667fa4ddc38718063cbbf64501ba4959584223` | 0x1 | OK | 0.0009 → 0.0012 | 0.000050233 | sponsor |
| A uses credit: run(1) | `0xad16ef1a57fb6826d0b8bb034ba463453948442102bdd61c03f3876bf3b1b5aa` | 0x1 | OK | 0.0012 → 0.0015 | 0.000050233 | sponsor |
| **A over the credit limit** | `0x720d6aa2ff95551c033d8f369f4fbff72f2a107c5ab4f9439a4f53aeac130adb` | 0x0 | OVER_CREDIT_LIMIT | 0.0015 → 0.0015 | 0.000041285 | sender |
| A uses credit again | `0xdc083042f319d5cdbc8e3beaf2106864e068bf3e4ed883890db5baff758ce34d` | 0x1 | OK | 0 → 0.0003 | 0.000050724 | sponsor |
| **A overdue: frozen** | `0x45d39084890c3cba2e02ae80d348cc67842e570ddd77485f0e73af96f981e023` | 0x0 | OVERDUE | 0.0003 → 0.0003 | 0.00003615 | sender |
| A sponsored again after the late repay | `0xd056de79eb519e83a39ba732f3bc39b24a4cd4046c135c5355e84150edf3df54` | 0x1 | OK | 0 → 0.0003 | 0.000067824 | sponsor |
| **0-PROS player plays: the game repays the gas debt in the same tx** | `0x4d6bad4b0a424c4ae2f122bb0e1413e0cca4f0cf910ffd17cb040ba6dfec3b98` | 0x1 | OK | 0 → 0 | 0.000146563 | sponsor |

**Ordinary txs in between:**

| Step | Tx | Debt | Credit limit |
| --- | --- | --- | --- |
| Owner credits B back: booked minus the real fee from the receipt | `0x48691d9bc88170b6681e077dd82482554f17017f0cfd090a3cd5bf784b11a413` | 0.0003 → 0.000067824 | 0.0015 → 0.0015 |
| App repays B's remaining debt, exactly the real fee | `0xe982a8aae3de8e4eabb6b185c47db0234f8aa36a925a68131e877b59b7264cb0` | 0.000067824 → 0 | 0.0015 → 0.0015 |
| App repays A's full line on time | `0x3482f04594bbc1b90c938f25014f6548dd4759e184de05dedbb6f58be5520a95` | 0.0015 → 0 | 0.0015 → 0.0018 |
| A books 1 wei of debt with a plain willPay call | `0x653f7b9bde280d88643d674113a4795e545f4b36d888a872b9fca1f456174a71` | 0 → 1 wei | 0.0018 → 0.0018 |
| A repays the 1 wei: the limit does not move | `0xafe5ef4ce4e47aeecc2bec3e360973737298e5e9dfe97409a80f2a936fc5fbf8` | 1 wei → 0 | 0.0018 → 0.0018 |
| Owner advances the epoch | `0x0e4af43c763fbcbe19732950b10e570e4d450fdb8713cb85816a7891a1a2ea14` |  |  |
| Owner advances the epoch past A's due date | `0x7fb1c7db092f1e0ee74965f6fb15867a84d42e8fb25d0b47e7587e36a8144609` |  |  |
| A repays late from its own wallet | `0xea4624e467608c2bc91a288911efac45f0c5444fd17c0964e66b9315effb6fa9` | 0.0003 → 0 | 0.0018 → 0.0015 |
| Deploy RewardGame | `0xf17e8a975eafc93b8f00da576f3fb70040e81d5d6d5b447f1c470da72f04afb2` |  |  |
| Owner allowlists RewardGame | `0x27d4a1a2c6582c6db1ed17897c701c2884382ac8c2c82cf964fe39fe4184d399` |  |  |
| Give a fresh wallet gas for one activation tx | `0x4d34781dbe0aac7efd8427c27a01ee590fdab96bd1f6387829cc03ac8e301ed3` |  |  |
| Fresh wallet activates (nonce > 0) and is left with 0 PROS | `0x7fe658e381147461fd2297e93c7c31dcc762a088f126d2253dc431d7c953fef4` |  |  |
| App enrolls the player | `0xb0cf3d2e3c73fdc1f8dd0001837af549e33980fcca27094354ff68376987b078` | 0 → 0 | 0 → 0.0015 |

What this shows:

- **Pay exactly what you used.** B's call booked 0.0003 PROS. The owner credited back the gap to the receipt's fee, and the app repaid the remaining 0.000067824 PROS, which is the real gas cost.
- **The limit holds.** With its line full, A is declined. Its debt does not move, the vault pays nothing, and A pays that tx's gas.
- **An app revert still books debt**, because the vault really spent the gas.
- **Credit growth has to be paid for.** Repaying a full line on time raised A's limit from 0.0015 to 0.0018 PROS. Booking and repaying 1 wei through a plain `willPay` call changed nothing.
- **Overdue means frozen.** Two epochs later A was declined with `OVERDUE`. Repaying late unfroze it and reset the limit to 0.0015.
- **A player with 0 PROS played for free and ended with no debt.** The wallet held exactly 0 before the tx. Inside that one tx the game repaid the 0.0003 PROS gas debt out of the 0.001 PROS reward, and the player received the other 0.0007.
- **The vault reconciles to the wei.** 45.001484975 − 0.000601658 (fees of the sponsored txs) + 0.002167824 (repaid) equals `lockedBalanceOf` at block 34634898: 45003051141000000001 wei.

## 2. On-chain boundaries against ChallengeSponsor

Run with starter kit v0.20.0 (`challenge:01`, `challenge:02`). Raw output: `evidence/challenge-sponsor/`. Both verdicts: `allPassed: true`.

| Case | Tx | Status | gasUsed | Who paid | Sender balance delta |
| --- | --- | --- | --- | --- | --- |
| C spoofs A's sponsorship | `0xb57b42e37ce0ffd7a5062acc26ef93a7817c45738075caee4bd8cc123d1e85d1` | 0x0, declined | 29,120 | C (sender) | -0.00002912 PROS |
| A tampers with the call | `0xa7ead3b950321e79951042e7c1d238fa3c1e2fb42c34d847109299d5f6d02548` | 0x0, declined | 27,399 | A (sender) | -0.000027399 PROS |
| A approved, then app reverts (`run(0)`) | `0xa9a2efc509b66b1dde46746a28eae6cafb5e426ae39de4ba923a68b94da83ea4` | 0x0, reverted | 34,233 | Sponsor | 0 |
| A calls `willPay` directly (type 0x02) | `0x66db82ffb12c35486f59e34886d28da837290e184da89372267055f4f6c4f62d` | 0x1 | 29,950 | A (sender) | -0.00002995 PROS |
| **B control `run(1)`** | `0x85898119ead2b1920c79b1803e5e13e56dd03f69cdce4bea5a7079f252eb903c` | **0x1** | 34,266 | Sponsor | **0** |

Effective gas price was 1 gwei for every tx.

### Fee attribution

- **Declined by the sponsor:** the tx is still included with status 0x0, and the **sender** pays its gas. The sender's balance drops by exactly `gasUsed × 1 gwei`, and A's and B's quotas are untouched. This differs from the proposal text, where a failed authorization makes the tx invalid. Atlantic v0.19 includes it.
- **Approved, then the app reverts:** the **sponsor** pays, the sender's balance delta is 0, and quota is still spent. The quota reserve was `gasLimit × maxFee = 150,000 × 10 gwei = 0.0015 PROS`, while the actual fee was `34,233 × 1 gwei ≈ 0.000034 PROS`. That is about 44 times more than the gas really cost.
- **Direct `willPay` call by A (type 0x02):** A pays as a normal tx and no sponsor budget moves.

CreditSponsor books the worst case too, since `willPay` must stay deterministic and cannot read the base fee. It caps the gas limit and the gas price, and `creditBack` returns the difference, as shown for B above.

## 3. Decisions with reasons, read-only

**Live on Atlantic** (`node scripts/onchain-preflight.mjs`, no keys): `willPay` and `decide` called at block 34634467. The reasons come from the contract. Output: `evidence/onchain-preflight.json`.

| Case | willPay | decide() |
| --- | --- | --- |
| B control: enrolled, allowlisted, within credit | true | `OK` |
| C calls willPay posing as A | false | `CALLER_NOT_SENDER` |
| C: wallet never enrolled (sybil) | false | `NOT_ENROLLED` |
| A targets a non-allowlisted contract | false | `TARGET_NOT_ALLOWED` |
| A attaches nonzero value | false | `BAD_SHAPE` |
| A puts gasLimit 1 over the cap | false | `GAS_OVER_CAP` |
| A signs a fee that would blow through the line | false | `OVER_CREDIT_LIMIT` |

**Local, full lifecycle** (`forge script script/Simulate.s.sol --tc Simulate`): 12 cases with debt before and after in `credit-sponsor/evidence/preflight-decisions.json`.

**Tests:** `forge test` runs 27 unit and fuzz tests. With `--fork-url https://atlantic.dplabs-internal.com` they also run against the real SponsorRegistry.

## 4. Deployment, and why there was a v1

Pharos locked 45 PROS for a first version, `0x921C48176ea5c231d36a12c2F9402eb44eE6ABaE` (`0xf51569a0f662a634dc6c025b03307aa00fba1f4c759a4878e18ddc9791af37a6`). It passed its own boundary run ([evidence at that commit](https://github.com/QuyTu9868/pharos-credit-sponsor/blob/6807090/SUBMISSION_PROOF.md)). An adversarial review then found three flaws, none of which exposed the vault's PROS:

| Flaw in v1 | Fix in the current version | Regression test |
| --- | --- | --- |
| Booking and repaying 1 wei, seven times, raised a credit limit to the maximum | A growth step costs a full line repaid on time | `test_dustCannotFarmCredit`, `testFuzz_growthIsPaidFor` |
| Anyone could lock 1 wei for the sponsor and make the owner's exit revert | `withdrawVault()` reads the balance itself | `test_vaultExitRoundTrip` |
| A 1 wei repay landing first broke an app's repay if it could not receive refunds | A failed refund no longer reverts | `test_frontRunRepayCannotBreakAppRepay` |

The current version also keeps each user in a single storage slot, which cut a sponsored `run(1)` on a first charge from 93,773 to 67,824 gas. With the organizers' approval the whole vault moved over:

| Step | Tx |
| --- | --- |
| Deploy CreditSponsor | `0x67f0c704fe864cff07708db4bcdf4d5b42f00394d6b0f95e6ad6c1216221d016` |
| Allowlist ReferenceApp | `0x72e03c4b24efd86d9288eafed10443f39e7dc6d10da7ccf1cf2911841d9353bd` |
| Registry `setMaxGasPrice(2 gwei)` | `0xc7cb80c7db5f8369a30d6ed7c28a3aeab7366f61c67702d3f6d8eaddd2e98e04` |
| Enroll A, enroll B | `0xa2d802aa3b3c874ab604aa3b386e61619f112200c844e66f1e43402b031bdd2e`, `0x353fe9fee07e621d9f588751ba1c37be84142f271d3f50907648bedb1007ca9e` |
| v1 `withdrawVault` | `0x07a7af83581533d6030efb9ffbe0daa0a481937bb883a86c91beb9f8e172654e` |
| v1 `claimVault`, 256 blocks later | `0xcf9ee977ced5c556b5bf6ec9706ec6a0eeaf776a734342363379051c5d45c6b9` |
| v1 `sweep` straight to the new sponsor | `0x61678fc1c6327b2ba401b3314013d2b8a272bdb129fa2a5d874f86c333c0893b` |
| `fundAndLock`: all 45.001484975 PROS locked | `0x17dc174b2ce35d972357c5af46381b2c334a5447cf1c32df101b8a059a1cb9ee` |

To reproduce the bytecode match without Sourcify, the exact compiler input and constructor arguments are in `credit-sponsor/evidence/`.

No private keys are included in this repository.
