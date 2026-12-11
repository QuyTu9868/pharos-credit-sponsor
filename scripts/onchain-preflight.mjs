// Live preflight: eth_call CreditSponsor.willPay on Atlantic for each boundary case.
// Read-only, no keys needed: node scripts/onchain-preflight.mjs
import { ethers } from "ethers";
import fs from "fs";

const RPC = process.env.PHAROS_RPC_URL || "https://atlantic.dplabs-internal.com";
const SPONSOR = "0x921C48176ea5c231d36a12c2F9402eb44eE6ABaE";
const APP = "0x8C8bd92385A2945b1C9Dc3e6E33b4b24E09c0983"; // ReferenceApp
const A = "0x5ef514219D6738e34D7148A083Da88DaaBeFfe28";
const B = "0x2080a9DFD57c2b4352b5C14D4a724D019E5931EF";
const C = "0x3245727C25D878f3d98Fa9a693c2C0F98884f803"; // never enrolled

const p = new ethers.JsonRpcProvider(RPC, 688689);
const abi = [
  "function willPay((uint256 chainId,address sender,uint64 nonce,uint64 gasLimit,uint256 maxFeePerGas,uint256 effectivePriorityFeePerGas,(address to,uint256 value,bytes data)[] calls,bytes payerData) ctx) returns (bool)",
];
const s = new ethers.Contract(SPONSOR, abi, p);
const runData = new ethers.Interface(["function run(uint256)"]).encodeFunctionData("run", [1]);

const block = await p.getBlock("latest");
const fee = 2n * 10n ** 9n;
// [case, caller, sender, target, value, gasLimit, expected reason]
const cases = [
  ["B control: enrolled, allowlisted, within credit", B, B, APP, 0n, 100_000n, "OK"],
  ["C calls willPay posing as A", C, A, APP, 0n, 100_000n, "CALLER_NOT_SENDER"],
  ["C: wallet never enrolled (sybil)", C, C, APP, 0n, 100_000n, "NOT_ENROLLED"],
  ["A targets a non-allowlisted contract", A, A, "0x000000000000000000000000000000000000dEaD", 0n, 100_000n, "TARGET_NOT_ALLOWED"],
  ["A attaches nonzero value", A, A, APP, 1n, 100_000n, "BAD_SHAPE"],
  ["A inflates gasLimit over the 150k cap", A, A, APP, 0n, 200_000n, "GAS_OVER_CAP"],
  ["A at the 150k gas cap", A, A, APP, 0n, 150_000n, "OK"],
];

const out = [];
let failed = 0;
for (const [name, caller, sender, to, value, gas, expected] of cases) {
  const ctx = [688689n, sender, 0n, gas, fee, 0n, [[to, value, runData]], "0x"];
  const tx = { from: caller, to: SPONSOR, data: s.interface.encodeFunctionData("willPay", [ctx]), blockTag: block.number };
  const [ok] = s.interface.decodeFunctionResult("willPay", await p.call(tx));
  const match = ok === (expected === "OK");
  if (!match) failed++;
  out.push({ case: name, block: block.number, caller, sender, to, value: String(value), gasLimit: String(gas), maxFeePerGas: String(fee), decision: ok ? "accept" : "reject", expectedReason: expected, matchesExpected: match });
  console.log(match ? "PASS" : "FAIL", ok ? "ACCEPT" : "REJECT", expected.padEnd(20), name);
}
fs.mkdirSync("evidence", { recursive: true });
fs.writeFileSync("evidence/onchain-preflight.json", JSON.stringify({ sponsor: SPONSOR, rpc: RPC, block: block.number, baseFee: String(block.baseFeePerGas), allMatched: failed === 0, cases: out }, null, 2));
console.log("wrote evidence/onchain-preflight.json at block", block.number);
if (failed) process.exit(1);
