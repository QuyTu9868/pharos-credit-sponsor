// Recheck evidence/credit-boundaries.json against the chain. Read-only, no keys:
//   node scripts/verify-evidence.mjs
import fs from "fs";
import { SPONSOR, eventSum, provider as p, registry } from "./lib/chain.mjs";

const j = JSON.parse(fs.readFileSync("evidence/credit-boundaries.json"));
let bad = 0;
const check = (ok, what) => {
  if (!ok) bad++;
  console.log(ok ? "PASS" : "FAIL", what);
};
check(j.sponsor.toLowerCase() === SPONSOR.toLowerCase(), "evidence is for " + SPONSOR);
let fees = 0n, repaid = 0n;
for (const x of j.steps) {
  const [tx, r] = await Promise.all([p.send("eth_getTransactionByHash", [x.txHash]), p.getTransactionReceipt(x.txHash)]);
  if (!tx || !r) { check(false, `${x.step}: not on chain`); continue; }
  const fee = r.gasUsed * r.gasPrice;
  const problems = [];
  if (x.kind === "0x53") {
    if (Number(tx.type) !== 0x53) problems.push("type " + tx.type);
    if (tx.payer?.toLowerCase() !== SPONSOR.toLowerCase()) problems.push("payer " + tx.payer);
    if (tx.from.toLowerCase() !== x.sender.toLowerCase()) problems.push("sender " + tx.from);
    if (r.status !== x.status) problems.push("status " + r.status);
    if (String(fee) !== x.fee) problems.push("fee " + fee);
    const booked = eventSum(r, "Charged", "cost");
    if (String(booked) !== x.booked) problems.push("booked " + booked);
    if ((booked > 0n) !== (x.paidBy === "sponsor")) problems.push("payer of gas");
    if (x.paidBy === "sponsor") fees += fee;
  } else if (r.status !== 1) problems.push("status " + r.status);
  repaid += eventSum(r, "Repaid", "amount");
  check(!problems.length, `${x.step}${problems.length ? ": " + problems.join(", ") : ""}`);
}
const [v0, v1] = await Promise.all([j.before.block, j.after.block].map((blockTag) => registry.lockedBalanceOf(SPONSOR, { blockTag })));
check(v0 - fees + repaid === v1, `vault ${v0} at block ${j.before.block} - fees ${fees} + repaid ${repaid} = ${v1} at block ${j.after.block}`);
console.log(bad ? `${bad} problem(s)` : "Evidence matches the chain.");
process.exit(bad ? 1 : 0);
