# CreditSponsor: use now, pay gas later

**Try it: https://gaslater.vercel.app.** Press "Play with 0 PROS". A wallet made in your browser plays a game on Atlantic with nothing in it, and the game repays the gas debt from the reward in the same transaction. It takes about 15 seconds and needs no wallet app.

A Track 1 sponsor policy for Pharos native sponsored transactions (`0x53`) on Atlantic testnet (chain 688689).

Most sponsor policies give each wallet a quota that resets every period. CreditSponsor turns sponsored gas into a credit line instead:

- The sponsor fronts gas and books `gasLimit × maxFeePerGas` as the sender's debt. `willPay` reads only signed fields and its own storage (no `block.timestamp`, `block.basefee`), so every node reaches the same decision.
- Only wallets an app has enrolled (after signup, a captcha, etc.) get credit. A fresh throwaway wallet has a limit of 0, so spinning up many wallets drains nothing.
- Each wallet has a credit limit. A request that would cross it is declined.
- Debt has a due date counted in epochs. The owner (or a keeper) calls `advanceEpoch()`, for example daily. An overdue wallet is frozen until it repays.
- The owner can exit the vault: `withdrawVault()`, then `claimVault()` after the registry delay, then `sweep(to)`. Locked PROS are never stranded.
- Anyone can repay for a user, for example a game paying from the player's rewards. Overpayment is refunded.
- Trust is paid for: the limit rises one step for every full credit line repaid on time (up to a cap), so booking and repaying dust earns nothing. Repaying late resets it.
- `creditBack` lets the owner return the gap between the booked worst case and the real fee, so a user can end up owing exactly the gas they used.
- Repayments are locked straight back into the SponsorRegistry vault, so the pool refills itself.

Use case: onboarding users with zero balance. They play or transact first, and settle gas once they earn or get funded.

## How it works

```mermaid
sequenceDiagram
    participant App as Your app (owner / enroller)
    participant U as User wallet (0 PROS)
    participant N as Pharos node
    participant S as CreditSponsor
    participant R as SponsorRegistry vault
    App->>S: enroll(user)
    U->>N: 0x53 tx, payer = CreditSponsor
    N->>S: willPay(ctx) as the user
    S-->>S: checks: caller, target, value, gas cap, enrolled, not overdue, debt + gasLimit*maxFee <= limit
    S-->>N: true (debt booked) or false (declined)
    N->>R: settle gasUsed * effectiveGasPrice from the vault
    App->>S: repay(user) with PROS, even inside the same tx (or the user repays)
    S->>R: lockFor(sponsor): repayment refills the vault
```

`willPay` reads only signed fields and its own storage, and writes only the sender's single `accounts` slot (checked by `test_willPayWritesOnlySenderSlots`), so sponsored txs from different users never serialise on the payer.

## Use it for your own app

[`RewardGame.sol`](credit-sponsor/src/examples/RewardGame.sol) is a complete integration in about 25 lines: each play earns a reward, and the game repays the player's gas debt out of it in the same transaction. On Atlantic a wallet holding 0 PROS played it, ended with no debt, and kept the rest of the reward.

1. Deploy `CreditSponsor` (see [Deploy.s.sol](credit-sponsor/script/Deploy.s.sol)) with the parameters below and call `setTarget(yourContract, true)`. The Atlantic registry is `0x6971878D08a820dCd2ac83a879752788aDE4F6C5`.
2. `setRegistryMaxGasPrice(cap)`, then `fundAndLock()` above the water level: about 20 PROS per gwei of cap on Atlantic, so 40 PROS at 2 gwei. For this challenge Pharos funded Track 1 vaults on request.
3. After signup or a captcha, call `enroll(user, true)`, or give your backend `setEnroller(backend, true)`. A wallet that has never been used also needs one ordinary activation transaction first (nonce > 0). `scripts/credit-boundaries.mjs` shows how to do it and leave the wallet at 0 PROS.
4. Send `0x53` txs naming the sponsor as payer (`scripts/lib/sponsored_tx.js`). Preview with `decide(ctx)` from the user's address: it returns the decline reason. Sign `maxFeePerGas` yourself (1.5 gwei here). `eth_gasPrice` returns 10 gwei, which is over the registry cap.
5. Run a keeper that calls `advanceEpoch()` once per billing period. Don't advance it during a vault exit.

| Parameter | How to choose it | Deployed value |
| --- | --- | --- |
| `maxGasLimit` | Gas of `willPay` + your call + any inline `repay`, plus a margin. All of it counts toward the tx's `gasLimit` | 200,000 |
| `baseLimit` | Calls a new user gets before repaying × `maxGasLimit` × the fee you sign | 5 calls = 0.0015 PROS |
| `limitStep` | Growth per full line repaid on time | 1 call = 0.0003 PROS |
| `maxLimit` | The most you accept to lose on one enrolled user | 15 calls = 0.0045 PROS |
| `termEpochs` | Epochs from the first unpaid charge to the due date | 1 |

Calling `repay` from a contract: it reverts only on zero value. Overpayment is refunded to the caller, so pay the exact debt or implement `receive()`; an unreturnable refund stays in the sponsor until the owner sweeps it.

When to prefer a plain daily quota: your app earns nothing per user, so nobody would ever repay.

## Layout

| Path | What |
| --- | --- |
| `credit-sponsor/src/CreditSponsor.sol` | The `willPay` policy |
| `credit-sponsor/src/ISponsor.sol` | 8-field `PaymentContext` (matches starter kit v0.20.0) |
| `credit-sponsor/src/examples/RewardGame.sol` | Example app that repays its players' gas debt from their rewards |
| `credit-sponsor/test/CreditSponsor.t.sol` | Foundry tests: boundaries, griefing and farming regressions, two fuzz tests |
| `credit-sponsor/test/CreditSponsor.fork.t.sol` | Same flow against the real Atlantic SponsorRegistry on a local fork: price cap, ERC-165-probed lock, credit, repay into the vault, exit, and the v1 to v2 vault move |
| `app/index.html` | Demo page: play with 0 PROS, try the decline rules live, look up and repay any account |
| `api/start.mjs` | The demo's backend: activates and enrolls one fresh wallet with an enroller-only key |
| `credit-sponsor/script/Deploy.s.sol` | Deploy script, allowlists the challenge ReferenceApp |
| `credit-sponsor/script/Simulate.s.sol` | Reproducible preflight decisions: `forge script script/Simulate.s.sol --tc Simulate` |
| `credit-sponsor/evidence/preflight-decisions.json` | Output: 12 cases with inputs, decision, reason, debt before/after |

## Run

```bash
cd credit-sponsor
forge install foundry-rs/forge-std --no-git
forge test
# against a local fork of Atlantic with the real registry
forge test --fork-url https://atlantic.dplabs-internal.com
```

On-chain boundary run (needs a funded sponsor vault): copy `.env.example` to `.env`, fill in the keys, then

```bash
npm ci
cd credit-sponsor && forge build && cd ..        # the runner deploys RewardGame from the build output
node scripts/credit-boundaries.mjs              # dry run: prints vault and account state
node scripts/credit-boundaries.mjs --broadcast  # sends real 0x53 txs, writes evidence/credit-boundaries.json
```

Recheck the published evidence against the chain, no keys needed: `npm ci && node scripts/verify-evidence.mjs`.

Demo page: `npm ci && node scripts/dev.mjs`, then open http://localhost:5173. It onboards a fresh browser wallet, sends a real `0x53` tx with 0 PROS, and lets you test the live decline rules. The "Play" button needs `PRIVATE_KEY_ENROLLER` in `.env`: a wallet the owner allowed with `setEnroller`, which can enroll users and nothing else.

Deploy (needs a funded deployer key in your environment, never commit it):

```bash
forge script script/Deploy.s.sol --rpc-url https://atlantic.dplabs-internal.com --private-key $PRIVATE_KEY_DEPLOYER --broadcast
```

The script also allowlists the ReferenceApp, sets the registry gas-price cap to 2 gwei and enrolls the challenge wallets A and B. The owner then calls `fundAndLock()`.

## Deployed

CreditSponsor on Atlantic: `0x3492C55C33994A2303295374eB4D0EBE09B64833`, source verified on [Sourcify](https://repo.sourcify.dev/688689/0x3492C55C33994A2303295374eB4D0EBE09B64833) (exact match). Evidence and tx hashes: [SUBMISSION_PROOF.md](SUBMISSION_PROOF.md).

| Script | What |
| --- | --- |
| `scripts/onchain-preflight.mjs` | Read-only `eth_call` of `willPay` and `decide` on Atlantic for 7 boundary cases |
| `scripts/verify-evidence.mjs` | Rechecks every tx and the vault balance in the evidence file. No keys |
| `scripts/credit-boundaries.mjs` | The real run: credit, decline, growth, overdue, 0-PROS player. Needs a funded vault |

## Known limits and next steps

- **Debt is booked at the worst case.** `willPay` cannot see `gasUsed` or the base fee, so it books `gasLimit × maxFeePerGas`, several times the real fee. `creditBack` returns the gap, but the owner has to call it, with numbers read from receipts. Next step: a keeper that credits back every sponsored tx.
- **Owner trust.** The owner (or enrollers it appoints) decides who gets credit, advances epochs, can forgive debt and can exit the vault. Ownership transfer is two-step. Next step: move it to a multisig, and run `advanceEpoch` from a public keeper.
- **Bad debt.** A user can walk away from what they owe. The loss is capped by their credit line, and only enrolled wallets get one. Next step: let an app post a bond that backs its users' credit.
- **Wallet support.** Common wallets cannot sign type `0x53` yet, so sponsored calls go through `scripts/lib/sponsored_tx.js` or an app backend. The user page covers status and repayment, which are normal transactions.
- **Refunds that cannot be delivered** stay in the sponsor contract. The owner should return them before calling `fundAndLock`, which locks everything the contract holds.

## AI use

Code was written with an AI assistant (Claude) under the author's direction. Design decisions and verification are the author's.

## License

MIT, see [LICENSE](LICENSE). `scripts/lib/sponsored_tx.js` is vendored from the Pharos starter kit under Apache-2.0.
