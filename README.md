# CreditSponsor: use now, pay gas later

A Track 1 sponsor policy for Pharos native sponsored transactions (`0x53`) on Atlantic testnet (chain 688689).

Most sponsor policies give each wallet a quota that resets every period. CreditSponsor turns sponsored gas into a credit line instead:

- The sponsor fronts gas and books `gasLimit × maxFeePerGas` as the sender's debt. `willPay` reads only signed fields and its own storage (no `block.timestamp`, `block.basefee`), so every node reaches the same decision.
- Only wallets an app has enrolled (after signup, a captcha, etc.) get credit. A fresh throwaway wallet has a limit of 0, so spinning up many wallets drains nothing.
- Each wallet has a credit limit. A request that would cross it is declined.
- Debt has a due date counted in epochs. The owner (or a keeper) calls `advanceEpoch()`, for example daily. An overdue wallet is frozen until it repays.
- The owner can exit the vault: `withdrawVault(amount)` (full locked balance), then `claimVault()` after the registry delay, then `sweep(to)`. Locked PROS are never stranded.
- Anyone can repay for a user, for example a game paying from the player's rewards. Overpayment is refunded.
- Repaying the full debt on time raises the limit (up to a cap). Repaying late resets it.
- Repayments are locked straight back into the SponsorRegistry vault, so the pool refills itself.

Use case: onboarding users with zero balance. They play or transact first, and settle gas once they earn or get funded.

## Layout

| Path | What |
| --- | --- |
| `credit-sponsor/src/CreditSponsor.sol` | The `willPay` policy |
| `credit-sponsor/src/ISponsor.sol` | 8-field `PaymentContext` (matches starter kit v0.20.0) |
| `credit-sponsor/test/CreditSponsor.t.sol` | Foundry tests, including a fuzz test that debt never exceeds the limit |
| `credit-sponsor/test/CreditSponsor.fork.t.sol` | Same flow against the real Atlantic SponsorRegistry on a local fork: price cap, ERC-165-probed lock, credit, repay into the vault, withdraw/claim/sweep |
| `app/index.html` | One-file user page: connect wallet, see limit/debt/due epoch, repay. No build step |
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

User page: serve `app/` with any static server (e.g. `npx serve app`) and open it in a browser with an EVM wallet.

Deploy (needs a funded deployer key in your environment, never commit it):

```bash
forge script script/Deploy.s.sol --rpc-url https://atlantic.dplabs-internal.com --private-key $PRIVATE_KEY_DEPLOYER --broadcast
```

After deploy, the owner calls `setRegistryMaxGasPrice(2 gwei)` and `fundAndLock()` with enough PROS to clear the registry water level.

## Deployed

CreditSponsor on Atlantic: `0x921C48176ea5c231d36a12c2F9402eb44eE6ABaE`. Evidence and tx hashes: [SUBMISSION_PROOF.md](SUBMISSION_PROOF.md).

| Script | What |
| --- | --- |
| `scripts/onchain-preflight.mjs` | Read-only `eth_call` of `willPay` on Atlantic for 7 boundary cases |
| `scripts/credit-boundaries.mjs` | Real sponsored txs: B control, revert books debt, over limit, repay, reopen. Needs a funded vault |

## Status

- Contract and local tests: done (18 tests pass).
- Deployed on Atlantic with registry `maxGasPrice` 2 gwei, A and B enrolled, live preflight done (7/7).
- Vault funding: requested via Track 1 funding.
- Boundary evidence against ChallengeSponsor: done (challenge 01 and 02 passed, B control succeeded).

## AI use

Code was written with an AI assistant (Claude) under the author's direction. Design decisions and verification are the author's.

## License

MIT
