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
    App->>S: repay(user) with PROS (or the user repays)
    S->>R: lockFor(sponsor): repayment refills the vault
```

`willPay` reads only signed fields and its own storage, and writes only the sender's `accounts` slots (checked by `test_willPayWritesOnlySenderSlots`), so sponsored txs from different users never serialise on the payer.

## Use it for your own app

1. Deploy `CreditSponsor(registry, maxGasLimit, baseLimit, limitStep, maxLimit, termEpochs)` and `setTarget(yourContract, true)`.
2. `setRegistryMaxGasPrice(cap)`, then `fundAndLock()` above the water level (blocks' max tx count × per-tx gas limit × cap; about 40 PROS at 2 gwei on Atlantic).
3. After signup or a captcha, call `enroll(user, true)`, or give your backend `setEnroller(backend, true)`.
4. Users send `0x53` txs naming the sponsor as payer (see `scripts/lib/sponsored_tx.js`). Read `availableCredit(user)` to show what is left.
5. Run a keeper that calls `advanceEpoch()` once per billing period, and repay for users from your app's revenue with `repay(user)`. To shut down: `withdrawVault`, wait 256 blocks, `claimVault`, `sweep`.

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

On-chain boundary run (needs a funded sponsor vault): copy `.env.example` to `.env`, fill in the keys, then

```bash
npm ci
node scripts/credit-boundaries.mjs              # dry run: prints vault and account state
node scripts/credit-boundaries.mjs --broadcast  # sends real 0x53 txs, writes evidence/credit-boundaries.json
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

- Contract and local tests: done (19 unit tests + fork tests against the real registry pass).
- Deployed on Atlantic with registry `maxGasPrice` 2 gwei, A and B enrolled, live preflight done (7/7).
- Vault funded by Pharos (45 PROS). Real sponsored txs done: B control, revert books debt, over limit declined, app repays, credit reopened, 0-PROS wallet served. Vault balance reconciles to the wei.
- Boundary evidence against ChallengeSponsor: done (challenge 01 and 02 passed, B control succeeded).

## Known limits and next steps

- **Debt is booked at the worst case.** `willPay` cannot see `gasUsed` or the base fee, so it books `gasLimit × maxFeePerGas`. The registry settles the real fee, so a user's debt was 2.4x to 4x the gas actually burned in our on-chain run. Mitigations today: a 150k gas cap, and clients signing 1.5 gwei under a 2 gwei registry cap. Next step: an owner `creditBack(user, amount)` computed off-chain from receipts.
- **Owner trust.** The owner (or enrollers it appoints) decides who gets credit, advances epochs and can forgive debt. Next step: put the owner behind a multisig, and run `advanceEpoch` from a public keeper.
- **Bad debt.** A user can walk away from what they owe. The loss is capped by their credit line, and only enrolled wallets get one. Next step: let an app post a bond that backs its users' credit.
- **Wallet support.** Common wallets cannot sign type `0x53` yet, so sponsored calls go through `scripts/lib/sponsored_tx.js` or an app backend. The user page covers status and repayment, which are normal transactions.
- **Explorer verification.** Pharosscan's `/verify_contract/verify` endpoint failed with a CORS error during the challenge. The exact compiler input and constructor arguments are in `credit-sponsor/evidence/`.

## AI use

Code was written with an AI assistant (Claude) under the author's direction. Design decisions and verification are the author's.

## License

MIT
