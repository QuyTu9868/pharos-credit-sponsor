// On-chain boundary run for CreditSponsor (needs the sponsor vault funded above the water level).
//   node scripts/credit-boundaries.mjs              dry run: prints the current state and the plan
//   node scripts/credit-boundaries.mjs --broadcast  sends real txs and writes evidence/credit-boundaries.json
// Needs PRIVATE_KEY_A, _B and _DEPLOYER (the sponsor owner, who also plays "the app") in .env.
// Every step asserts its expected outcome and stops at the first surprise.
import { ethers } from "ethers";
import fs from "fs";
import { signSponsoredTransaction } from "./lib/sponsored_tx.js";
import { DECISIONS, REFERENCE_APP, SPONSOR, app, eventSum, provider as p, registry, sponsor as s } from "./lib/chain.mjs";

const missing = ["PRIVATE_KEY_A", "PRIVATE_KEY_B", "PRIVATE_KEY_DEPLOYER"].filter((k) => !process.env[k]);
if (missing.length) {
  console.error(`Missing ${missing.join(", ")}. Copy .env.example to .env and fill in your challenge wallets and the sponsor owner key.`);
  process.exit(1);
}
const wallet = (k) => new ethers.Wallet(process.env[k], p);
const [A, B, OWNER] = ["PRIVATE_KEY_A", "PRIVATE_KEY_B", "PRIVATE_KEY_DEPLOYER"].map(wallet);
const GAS = await s.maxGasLimit();
const MAX_FEE = 1_500_000_000n; // debt books gasLimit * maxFee; >= base fee (1 gwei), <= registry cap (2 gwei)
const UNIT = GAS * MAX_FEE;

const steps = [];
const check = (ok, what) => {
  if (!ok) throw new Error("UNEXPECTED: " + what);
};
const snap = async (a) => {
  const [acc, limit, balance] = await Promise.all([s.accounts(a), s.creditLimit(a), p.getBalance(a)]);
  return { debt: acc.debt, limit, balance };
};
const save = (extra = {}) =>
  fs.writeFileSync("evidence/credit-boundaries.json", JSON.stringify({ sponsor: SPONSOR, before, steps, ...extra }, (_, v) => (typeof v === "bigint" ? String(v) : v), 2) + "\n");

/** Send one 0x53 tx and check who paid and what was booked. expect: "OK" or the decline reason. */
async function sponsored(step, w, expect, { to = REFERENCE_APP, data = app.encodeFunctionData("run", [1]), status = expect === "OK" ? 1 : 0 } = {}) {
  const nonce = BigInt(await p.getTransactionCount(w.address, "pending"));
  const ctx = [688689n, w.address, nonce, GAS, MAX_FEE, 0n, [[to, 0n, data]], "0x"];
  const decision = DECISIONS[Number(await s.decide.staticCall(ctx, { from: w.address }))];
  check(decision === expect, `${step}: decide() says ${decision}, expected ${expect}`);
  const before = await snap(w.address);
  const signed = signSponsoredTransaction(w, { chainId: 688689n, nonce, maxPriorityFeePerGas: 0n, maxFeePerGas: MAX_FEE, gasLimit: GAS, to, value: 0n, data, payer: SPONSOR });
  const txHash = await p.send("eth_sendRawTransaction", [signed.raw]);
  const r = await p.waitForTransaction(txHash, 1, 120_000);
  const after = await snap(w.address);
  const fee = r.gasUsed * r.gasPrice;
  const row = { step, kind: "0x53", sender: w.address, txHash, block: r.blockNumber, decision, status: r.status, gasUsed: r.gasUsed, fee, booked: eventSum(r, "Charged", "cost"), repaid: eventSum(r, "Repaid", "amount"), paidBy: expect === "OK" ? "sponsor" : "sender", before, after };
  steps.push(row);
  save();
  check(r.status === status, `${step}: status ${r.status}`);
  check(row.booked === (expect === "OK" ? UNIT : 0n), `${step}: booked ${row.booked}`);
  if (expect !== "OK") check(before.balance - after.balance === fee, `${step}: a declined sender pays the gas`);
  else if (to === REFERENCE_APP) check(after.balance === before.balance, `${step}: a sponsored sender pays nothing`);
  console.log(`${step}\n   ${decision}, status ${r.status}, booked ${row.booked}, fee ${fee} paid by ${row.paidBy}, debt ${before.debt} -> ${after.debt}\n   ${txHash}`);
  return row;
}

/** Send an ordinary tx and record it, with the state of `user` before and after. */
async function normal(step, send, user) {
  const before = user && (await snap(user));
  const tx = await send();
  const r = await tx.wait();
  const row = { step, kind: "normal", sender: tx.from, txHash: tx.hash, block: r.blockNumber, status: r.status, repaid: eventSum(r, "Repaid", "amount"), creditedBack: eventSum(r, "CreditedBack", "amount"), user, before, after: user && (await snap(user)) };
  steps.push(row);
  save();
  check(r.status === 1, step);
  console.log(`${step}\n   ${user ? `debt ${before.debt} -> ${row.after.debt}, limit ${before.limit} -> ${row.after.limit}` : "done"}\n   ${tx.hash}`);
  return row;
}

const before = { block: await p.getBlockNumber(), vaultLocked: await registry.lockedBalanceOf(SPONSOR), registryMaxGasPrice: await registry.maxGasPriceOf(SPONSOR), epoch: await s.epoch(), A: await snap(A.address), B: await snap(B.address) };
console.log(before);
if (!process.argv.includes("--broadcast")) {
  console.log("Dry run. --broadcast sends: B control and creditBack, A revert / full line / over limit / app repay / growth, dust farming attempt, overdue freeze and late repay, then a 0-PROS player whose game repays the gas debt inside the same 0x53 tx.");
  process.exit(0);
}
check(before.vaultLocked > 0n, "vault is empty");
const own = s.connect(OWNER);

// 1. Control, then settle B at the real fee: creditBack the gap, the app repays what is left.
const control = await sponsored("B control: run(1)", B, "OK");
await normal("Owner credits B back: booked minus the real fee from the receipt", () => own.creditBack(B.address, control.booked - control.fee), B.address);
const settled = await normal("App repays B's remaining debt, exactly the real fee", () => own.repay(B.address, { value: control.fee }), B.address);
check(settled.after.debt === 0n && settled.repaid === control.fee, "B settled at the real fee");

// 2. Credit line: an app revert still books debt, the line fills, over the limit is declined.
await sponsored("A app revert: run(0) still books debt", A, "OK", { data: app.encodeFunctionData("run", [0]), status: 0 });
while ((await snap(A.address)).debt + UNIT <= (await snap(A.address)).limit) await sponsored("A uses credit: run(1)", A, "OK");
await sponsored("A over the credit limit", A, "OVER_CREDIT_LIMIT");
const line = await snap(A.address);
const grown = await normal("App repays A's full line on time", () => own.repay(A.address, { value: line.debt }), A.address);
check(grown.after.limit > grown.before.limit && grown.after.balance === grown.before.balance, "limit grows, A pays nothing");

// 3. Dust cannot farm the limit: book 1 wei through a plain willPay call, repay it, nothing grows.
const dust = [688689n, A.address, 0n, 1n, 1n, 0n, [[REFERENCE_APP, 0n, "0x"]], "0x"];
await normal("A books 1 wei of debt with a plain willPay call", () => s.connect(A).willPay(dust), A.address);
const farm = await normal("A repays the 1 wei: the limit does not move", () => s.connect(A).repay(A.address, { value: 1n }), A.address);
check(farm.after.limit === farm.before.limit && farm.after.debt === 0n, "dust earns nothing");

// 4. Overdue: two epochs later A is frozen; paying late unfreezes it and restarts its record.
await sponsored("A uses credit again", A, "OK");
await normal("Owner advances the epoch", () => own.advanceEpoch());
await normal("Owner advances the epoch past A's due date", () => own.advanceEpoch());
await sponsored("A overdue: frozen", A, "OVERDUE");
const late = await normal("A repays late from its own wallet", () => s.connect(A).repay(A.address, { value: UNIT }), A.address);
check(late.after.limit < late.before.limit && late.after.debt === 0n, "late repay resets the record");
await sponsored("A sponsored again after the late repay", A, "OK");

// 5. A player who owns 0 PROS: the game repays their gas debt from the reward, inside the same 0x53 tx.
const art = JSON.parse(fs.readFileSync("credit-sponsor/out/RewardGame.sol/RewardGame.json"));
const game = await new ethers.ContractFactory(art.abi, art.bytecode.object, OWNER).deploy(SPONSOR, { value: ethers.parseEther("0.003") });
await game.waitForDeployment();
const gameAddr = await game.getAddress();
steps.push({ step: "Deploy RewardGame", kind: "normal", txHash: game.deploymentTransaction().hash, contract: gameAddr });
await normal("Owner allowlists RewardGame", () => own.setTarget(gameAddr, true));
const Z = ethers.Wallet.createRandom(p); // used once: ends up holding only its small testnet reward
const price = (await p.getFeeData()).gasPrice;
await normal("Give a fresh wallet gas for one activation tx", () => OWNER.sendTransaction({ to: Z.address, value: 21_000n * price }));
await normal("Fresh wallet activates (nonce > 0) and is left with 0 PROS", () => Z.sendTransaction({ to: OWNER.address, value: 0n, gasLimit: 21_000n, gasPrice: price, type: 0 }));
await normal("App enrolls the player", () => own.enroll(Z.address, true), Z.address);
check((await p.getBalance(Z.address)) === 0n, "player holds exactly 0");
const play = await sponsored("0-PROS player plays: the game repays the gas debt in the same tx", Z, "OK", { to: gameAddr, data: app.encodeFunctionData("play") });
check(play.after.debt === 0n && play.repaid === UNIT && play.after.balance > 0n, "debt cleared and reward received");

// Vault reconciliation: before - real fees of sponsored txs + everything repaid, to the wei.
const sum = (f) => steps.reduce((a, x) => a + (f(x) ?? 0n), 0n);
const fees = sum((x) => (x.paidBy === "sponsor" ? x.fee : 0n));
const repaid = sum((x) => x.repaid);
const after = { block: await p.getBlockNumber(), vaultLocked: await registry.lockedBalanceOf(SPONSOR) };
const reconciliation = { sponsoredFees: fees, repaid, expected: before.vaultLocked - fees + repaid, actual: after.vaultLocked };
save({ after, reconciliation });
check(reconciliation.expected === reconciliation.actual, "vault reconciles");
console.log("\nAll steps as expected. Vault reconciles to the wei:", reconciliation);
