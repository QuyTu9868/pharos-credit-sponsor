// On-chain boundary run for CreditSponsor (needs the sponsor vault funded above the water level).
//   node scripts/credit-boundaries.mjs              dry run: prints the plan and current state
//   node scripts/credit-boundaries.mjs --broadcast  sends real 0x53 txs from A and B, writes evidence
// Reads PRIVATE_KEY_A / PRIVATE_KEY_B from ./.env or starter-kit/.env. Never commit those files.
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

const BROADCAST = process.argv.includes("--broadcast");
const RPC = process.env.PHAROS_RPC_URL || "https://atlantic.dplabs-internal.com";
const SPONSOR = "0x921C48176ea5c231d36a12c2F9402eb44eE6ABaE";
const REGISTRY = "0x6971878D08a820dCd2ac83a879752788aDE4F6C5";
const APP = "0x8C8bd92385A2945b1C9Dc3e6E33b4b24E09c0983";
const GAS = 200_000n; // the policy's per-tx cap
const MAX_FEE = 2_000_000_000n; // must stay <= the registry maxGasPrice set for the sponsor

const p = new ethers.JsonRpcProvider(RPC, 688689);
const A = new ethers.Wallet(process.env.PRIVATE_KEY_A, p);
const B = new ethers.Wallet(process.env.PRIVATE_KEY_B, p);
const s = new ethers.Contract(SPONSOR, [
  "function accounts(address) view returns (uint256 debt,uint64 dueAt,uint32 onTimeRepays)",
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
  };
  console.log(label, "status", r.status, "debt +", row.debtDelta, "sender paid", -BigInt(row.senderBalanceDelta), hash);
  return row;
}

const state = {
  block: await p.getBlockNumber(),
  vaultLocked: String(await reg.lockedBalanceOf(SPONSOR)),
  vaultMaxGasPrice: String(await reg.maxGasPriceOf(SPONSOR)),
  A: await snap(A), B: await snap(B),
};
console.log(JSON.stringify(state, null, 2));
if (!BROADCAST) {
  console.log("dry run. Plan: B control, A revert (still books debt), A fills credit, A over limit (declined), A repays, A sponsored again.");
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
const debt = (await s.accounts(A.address)).debt;
const rp = await s.connect(A).repay(A.address, { value: debt });
const rr = await rp.wait();
steps.push({ step: "A repays full debt on time (normal tx)", txHash: rp.hash, blockIncluded: rr.blockNumber, status: rr.status, repaid: String(debt), after: await snap(A) });
console.log("A repaid", String(debt), rp.hash);
steps.push(await sponsored("A after repay: credit reopened", A, 1n));

fs.mkdirSync("evidence", { recursive: true });
fs.writeFileSync("evidence/credit-boundaries.json", JSON.stringify({ sponsor: SPONSOR, before: state, steps, final: { A: await snap(A), B: await snap(B) } }, null, 2));
console.log("wrote evidence/credit-boundaries.json");
