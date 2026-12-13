// On-chain boundary run for CreditSponsor (needs the sponsor vault funded above the water level).
//   node scripts/credit-boundaries.mjs              dry run: prints the plan and current state
//   node scripts/credit-boundaries.mjs --broadcast  sends real 0x53 txs from A and B, writes evidence
// Reads PRIVATE_KEY_A / _B / _DEPLOYER from ./.env or starter-kit/.env. Never commit those files.
// The deployer is the sponsor owner and plays "the app": it enrolls users and repays on their behalf.
import { ethers } from "ethers";
import fs from "fs";
import { signSponsoredTransaction } from "./lib/sponsored_tx.js";

for (const f of [".env", "starter-kit/.env"]) {
  if (!fs.existsSync(f)) continue;
  for (const l of fs.readFileSync(f, "utf8").split(/\r?\n/)) {
    const m = l.match(/^([A-Z_]+)=(.+)$/);
    if (m && !process.env[m[1]]) process.env[m[1]] = m[2].trim();
  }
}

const missing = ["PRIVATE_KEY_A", "PRIVATE_KEY_B", "PRIVATE_KEY_DEPLOYER"].filter((k) => !process.env[k]);
if (missing.length) {
  console.error(`Missing ${missing.join(", ")}. Copy .env.example to .env and fill in your challenge wallets and the sponsor owner key.`);
  process.exit(1);
}
const BROADCAST = process.argv.includes("--broadcast");
const RPC = process.env.PHAROS_RPC_URL || "https://atlantic.dplabs-internal.com";
const SPONSOR = "0x921C48176ea5c231d36a12c2F9402eb44eE6ABaE";
const REGISTRY = "0x6971878D08a820dCd2ac83a879752788aDE4F6C5";
const APP = "0x8C8bd92385A2945b1C9Dc3e6E33b4b24E09c0983";
const GAS = 150_000n; // the policy's per-tx cap (setPolicy). Measured on-chain: 94k first charge, 56k later, incl. willPay
const MAX_FEE = 1_500_000_000n; // debt books gasLimit * maxFee; must stay >= base fee (1 gwei) and <= registry cap (2 gwei)

const p = new ethers.JsonRpcProvider(RPC, 688689);
const A = new ethers.Wallet(process.env.PRIVATE_KEY_A, p);
const B = new ethers.Wallet(process.env.PRIVATE_KEY_B, p);
const OWNER = new ethers.Wallet(process.env.PRIVATE_KEY_DEPLOYER, p);
// A brand-new wallet that will hold exactly 0 PROS. Created once and kept in .env so reruns reuse it.
if (!process.env.PRIVATE_KEY_ZERO) {
  process.env.PRIVATE_KEY_ZERO = ethers.Wallet.createRandom().privateKey;
  fs.appendFileSync(".env", `PRIVATE_KEY_ZERO=${process.env.PRIVATE_KEY_ZERO}\n`);
}
const Z = new ethers.Wallet(process.env.PRIVATE_KEY_ZERO, p);
const s = new ethers.Contract(SPONSOR, [
  "function accounts(address) view returns (uint256 debt,uint64 dueEpoch,uint32 onTimeRepays)",
  "function enrolled(address) view returns (bool)",
  "function enroll(address,bool)",
  "function creditLimit(address) view returns (uint256)",
  "function repay(address) payable",
], p);
const reg = new ethers.Contract(REGISTRY, [
  "function lockedBalanceOf(address) view returns (uint256)",
  "function maxGasPriceOf(address) view returns (uint256)",
], p);
const app = new ethers.Interface(["function run(uint256)"]);

const snap = async (w) => {
  const [acc, limit, bal] = await Promise.all([s.accounts(w.address), s.creditLimit(w.address), p.getBalance(w.address)]);
  return { debt: String(acc.debt), limit: String(limit), onTimeRepays: Number(acc.onTimeRepays), balance: String(bal) };
};

// One sponsored call to ReferenceApp.run(n). run(0) reverts in the app.
async function sponsored(label, w, n) {
  const before = await snap(w);
  const block = await p.getBlockNumber();
  const signed = signSponsoredTransaction(w, {
    chainId: 688689n, nonce: BigInt(await p.getTransactionCount(w.address, "pending")),
    maxPriorityFeePerGas: 0n, maxFeePerGas: MAX_FEE, gasLimit: GAS,
    to: APP, value: 0n, data: app.encodeFunctionData("run", [n]), payer: SPONSOR,
  });
  const hash = await p.send("eth_sendRawTransaction", [signed.raw]);
  const r = await p.waitForTransaction(hash, 1, 120_000);
  const after = await snap(w);
  const row = {
    step: label, sender: w.address, txHash: hash, blockBefore: block, blockIncluded: r.blockNumber,
    status: r.status, gasUsed: String(r.gasUsed), effectiveGasPrice: String(r.gasPrice),
    debtBefore: before.debt, debtAfter: after.debt, debtDelta: String(BigInt(after.debt) - BigInt(before.debt)),
    senderBalanceDelta: String(BigInt(after.balance) - BigInt(before.balance)),
    actualFee: String(r.gasUsed * r.gasPrice), // what the chain charged for this tx
  };
  console.log(label, "status", r.status, "debt +", row.debtDelta, "sender paid", -BigInt(row.senderBalanceDelta), hash);
  return row;
}

const state = {
  block: await p.getBlockNumber(),
  vaultLocked: String(await reg.lockedBalanceOf(SPONSOR)),
  vaultMaxGasPrice: String(await reg.maxGasPriceOf(SPONSOR)),
  A: await snap(A), B: await snap(B), zeroWallet: { address: Z.address, ...(await snap(Z)) },
};
console.log(JSON.stringify(state, null, 2));
if (!BROADCAST) {
  console.log("dry run. Plan: B control, A revert (still books debt), A fills credit, A over limit (declined), the app repays for A, A sponsored again, then a 0-PROS wallet is enrolled and sponsored.");
  process.exit(0);
}

const steps = [];
steps.push(await sponsored("B control: run(1)", B, 1n));
steps.push(await sponsored("A revert: run(0) still books debt", A, 0n));
// Fill A's line until the policy declines (declined tx is included with status 0, sender pays its gas).
for (let i = 0; i < 10; i++) {
  const row = await sponsored(`A fill ${i + 1}`, A, 1n);
  steps.push(row);
  if (row.debtDelta === "0") { row.step = "A over credit limit: declined"; break; }
}
// The app pays A's gas debt (e.g. out of A's in-game rewards). A spends nothing.
const debt = (await s.accounts(A.address)).debt;
const aBal = await p.getBalance(A.address);
const rp = await s.connect(OWNER).repay(A.address, { value: debt });
const rr = await rp.wait();
steps.push({ step: "App repays A's full debt on time (third party, normal tx)", payer: OWNER.address, txHash: rp.hash, blockIncluded: rr.blockNumber, status: rr.status, repaid: String(debt), aBalanceDelta: String((await p.getBalance(A.address)) - aBal), after: await snap(A) });
console.log("app repaid A's", String(debt), rp.hash);
steps.push(await sponsored("A after repay: credit reopened and limit grown", A, 1n));

// Zero-balance user: activate once (nonce > 0), drain to exactly 0, enroll, then use the app gas-free.
if ((await p.getTransactionCount(Z.address)) === 0) {
  const price = (await p.getFeeData()).gasPrice;
  const fund = await OWNER.sendTransaction({ to: Z.address, value: 21_000n * price });
  await fund.wait();
  const back = await Z.sendTransaction({ to: OWNER.address, value: 0n, gasLimit: 21_000n, gasPrice: price, type: 0 });
  await back.wait(); // spends the whole balance on gas: Z ends at 0 PROS with nonce 1
  steps.push({ step: "Activate zero wallet (one normal tx, balance drained to 0)", fundTx: fund.hash, activationTx: back.hash, balanceAfter: String(await p.getBalance(Z.address)) });
}
if (!(await s.enrolled(Z.address))) {
  const en = await s.connect(OWNER).enroll(Z.address, true);
  await en.wait();
  steps.push({ step: "App enrolls zero wallet", txHash: en.hash });
}
steps.push(await sponsored("0-PROS wallet calls the app gas-free", Z, 1n));

fs.mkdirSync("evidence", { recursive: true });
// Fee reconciliation: debt booked up front (gasLimit * maxFee) vs what the chain charged.
const reconciliation = steps.filter((x) => x.actualFee).map((x) => ({
  step: x.step, txHash: x.txHash, status: x.status, bookedDebt: x.debtDelta, actualFee: x.actualFee,
  paidBy: x.debtDelta !== "0" ? "sponsor" : "sender (declined)",
  bookedOverActual: x.debtDelta !== "0" ? (Number(x.debtDelta) / Number(x.actualFee)).toFixed(1) + "x" : "-",
}));
console.table(reconciliation);
fs.writeFileSync("evidence/credit-boundaries.json", JSON.stringify({ sponsor: SPONSOR, before: state, steps, reconciliation, final: { A: await snap(A), B: await snap(B), zeroWallet: await snap(Z) } }, null, 2));
console.log("wrote evidence/credit-boundaries.json");
