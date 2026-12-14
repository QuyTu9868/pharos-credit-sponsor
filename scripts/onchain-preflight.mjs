// Live preflight: eth_call CreditSponsor.willPay and decide() on Atlantic for each boundary case.
// Read-only, no keys needed: node scripts/onchain-preflight.mjs
// The reason column comes from the contract (decide), not from this script.
import { ethers } from "ethers";
import fs from "fs";
import { DECISIONS, REFERENCE_APP, SPONSOR, app, provider, sponsor } from "./lib/chain.mjs";

const A = "0x5ef514219D6738e34D7148A083Da88DaaBeFfe28";
const B = "0x2080a9DFD57c2b4352b5C14D4a724D019E5931EF";
const C = "0x3245727C25D878f3d98Fa9a693c2C0F98884f803"; // never enrolled
const fee = 1_500_000_000n;
const cap = await sponsor.maxGasLimit();

// [case, caller, sender, target, value, gasLimit, expected decision]
const cases = [
  ["B control: enrolled, allowlisted, within credit", B, B, REFERENCE_APP, 0n, cap, "OK"],
  ["C calls willPay posing as A", C, A, REFERENCE_APP, 0n, cap, "CALLER_NOT_SENDER"],
  ["C: wallet never enrolled (sybil)", C, C, REFERENCE_APP, 0n, cap, "NOT_ENROLLED"],
  ["A targets a non-allowlisted contract", A, A, "0x000000000000000000000000000000000000dEaD", 0n, cap, "TARGET_NOT_ALLOWED"],
  ["A attaches nonzero value", A, A, REFERENCE_APP, 1n, cap, "BAD_SHAPE"],
  ["A puts gasLimit 1 over the cap", A, A, REFERENCE_APP, 0n, cap + 1n, "GAS_OVER_CAP"],
  ["A signs a fee that would blow through the line", A, A, REFERENCE_APP, 0n, cap, "OVER_CREDIT_LIMIT", 1_000_000_000_000n],
];

const block = await provider.getBlock("latest");
const out = [];
for (const [name, from, sender, to, value, gasLimit, expected, maxFee = fee] of cases) {
  const ctx = [688689n, sender, 0n, gasLimit, maxFee, 0n, [[to, value, app.encodeFunctionData("run", [1])]], "0x"];
  const opts = { from, blockTag: block.number };
  const decision = DECISIONS[Number(await sponsor.decide.staticCall(ctx, opts))];
  const willPay = await sponsor.willPay.staticCall(ctx, opts);
  const pass = decision === expected && willPay === (expected === "OK");
  out.push({ case: name, caller: from, sender, to, value: String(value), gasLimit: String(gasLimit), maxFeePerGas: String(maxFee), willPay, decision, expected, pass });
  console.log(pass ? "PASS" : "FAIL", willPay ? "ACCEPT" : "REJECT", decision.padEnd(20), name);
}
const allPassed = out.every((x) => x.pass);
fs.writeFileSync("evidence/onchain-preflight.json", JSON.stringify({ sponsor: SPONSOR, block: block.number, baseFee: String(block.baseFeePerGas), allPassed, cases: out }, null, 2) + "\n");
console.log("wrote evidence/onchain-preflight.json at block", block.number);
process.exit(allPassed ? 0 : 1);
